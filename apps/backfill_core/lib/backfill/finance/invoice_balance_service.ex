# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.InvoiceBalanceService do
  @moduledoc """
  Recalculates invoice balance from all :settles edges targeting the invoice.

  This is the single source of truth for invoice balance — both payments and
  credit memo applications create :settles edges, and this service sums them
  all to determine amount_paid and balance_due.
  """

  require Logger
  require Ash.Query

  alias Backfill.DocumentGraph
  alias Backfill.Domains.Finance
  alias Backfill.Resources.DocumentEdge
  alias Backfill.Resources.Finance.Invoice

  @doc """
  Recalculate balance_due from all :settles edges targeting this invoice.

  Sums metadata["amount"] across all edges (from both payments and credit memos)
  and updates the invoice via the :update_balance action.

  Returns `{:ok, updated_invoice}` or `{:error, reason}`.
  """
  @spec recalculate(binary(), binary()) :: {:ok, Invoice.t()} | {:error, term()}
  def recalculate(tenant_id, invoice_id) do
    # Get all :settles edges targeting this invoice
    settlement_edges = DocumentGraph.get_settlement_chain(invoice_id, tenant_id)

    # Sum amounts from edge metadata
    total_paid =
      settlement_edges
      |> Enum.reject(fn %{edge: edge} ->
        get_in(edge.metadata || %{}, ["application_status"]) == "withdrawn"
      end)
      |> Enum.map(fn %{edge: edge} ->
        edge.metadata
        |> Map.get("amount", "0")
        |> ensure_decimal()
      end)
      |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

    # Update invoice balance
    case Finance.get_canonical_invoice(invoice_id, tenant: tenant_id, authorize?: false) do
      {:ok, invoice} ->
        invoice
        |> Ash.Changeset.for_update(:update_balance, %{amount_paid: total_paid})
        |> Ash.update(tenant: tenant_id, authorize?: false)

      {:error, reason} ->
        Logger.error(
          "[InvoiceBalanceService] Failed to load invoice #{invoice_id}: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end

  @doc """
  Batch recalculate all open invoices for a customer.

  Returns a list of `{:ok, invoice}` or `{:error, reason}` results.
  """
  @spec recalculate_for_customer(binary(), binary()) :: [{:ok, Invoice.t()} | {:error, term()}]
  def recalculate_for_customer(tenant_id, customer_id) do
    invoices =
      Invoice
      |> Ash.Query.filter(
        customer_id == ^customer_id and
          approval_status in [:draft, :approved] and
          payment_status in [:unpaid, :partially_paid, nil]
      )
      |> Ash.read!(tenant: tenant_id, authorize?: false)

    invoice_ids = Enum.map(invoices, & &1.id)

    # Batch-fetch all :settles edges targeting these invoices in one query
    edges_by_invoice =
      if invoice_ids != [] do
        DocumentEdge
        |> Ash.Query.filter(target_document_id in ^invoice_ids and edge_type == :settles)
        |> Ash.read!(tenant: tenant_id, authorize?: false)
        |> Enum.group_by(& &1.target_document_id)
      else
        %{}
      end

    Enum.map(invoices, fn invoice ->
      edges = Map.get(edges_by_invoice, invoice.id, [])

      total_paid =
        edges
        |> Enum.reject(fn edge ->
          get_in(edge.metadata || %{}, ["application_status"]) == "withdrawn"
        end)
        |> Enum.map(fn edge ->
          edge.metadata |> Map.get("amount", "0") |> ensure_decimal()
        end)
        |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

      invoice
      |> Ash.Changeset.for_update(:update_balance, %{amount_paid: total_paid})
      |> Ash.update(tenant: tenant_id, authorize?: false)
    end)
  end

  defp ensure_decimal(%Decimal{} = d), do: d
  defp ensure_decimal(amount) when is_binary(amount), do: Decimal.new(amount)
  defp ensure_decimal(amount) when is_number(amount), do: Decimal.new(amount)
  defp ensure_decimal(_), do: Decimal.new(0)
end
