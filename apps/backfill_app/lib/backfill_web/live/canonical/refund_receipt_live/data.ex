# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.RefundReceiptLive.Data do
  @moduledoc false

  alias BackfillWeb.Components.LineItemsEditor
  alias BackfillWeb.Live.Canonical.DocumentFormHelpers

  import Phoenix.Component, only: [assign: 3, to_form: 1]
  import Phoenix.LiveView, only: [push_navigate: 2, put_flash: 3]
  use BackfillWeb, :verified_routes
  require Ash.Query
  alias Ash.Query
  alias Backfill.Domains.Procurement
  alias Backfill.Finance.SalesList
  alias BackfillWeb.Helpers.DocumentDetail
  alias BackfillWeb.Helpers.ListPage.Pagination
  alias BackfillWeb.Live.Canonical.DocumentLineItems
  import BackfillWeb.Live.Canonical.DocumentFormHelpers, only: [load_customer: 3]
  import BackfillWeb.Helpers.Formatting, only: [truncate_id: 1]

  # ============================================================================
  # Data Loading
  # ============================================================================

  defp list_query(socket) do
    Pagination.query(socket, &SalesList.refund_receipts/4,
      customer_id: socket.assigns[:customer_filter]
    )
  end

  def load_refund_receipts(socket) do
    tenant = socket.assigns.tenant

    Pagination.load(
      socket,
      list_query(socket),
      [refund_receipts: [], grouped_refund_receipts: nil, customers: %{}],
      fn socket, receipts ->
        customers = load_customers_for_receipts(receipts, tenant.id, socket.assigns[:actor])

        grouped =
          if socket.assigns.group_by, do: group_receipts(receipts, socket.assigns.group_by)

        socket
        |> assign(:refund_receipts, receipts)
        |> assign(:grouped_refund_receipts, grouped)
        |> assign(:customers, customers)
      end
    )
  end

  def load_refund_receipt_detail(socket, receipt_id) do
    tenant = socket.assigns.tenant

    with {:ok, receipt} <-
           Procurement.get_canonical_refund_receipt(receipt_id,
             tenant: tenant.id,
             actor: socket.assigns[:actor]
           ),
         {:ok, detail} <- DocumentDetail.load(receipt.id, tenant.id) do
      customer = load_customer(receipt.customer_id, tenant.id, socket.assigns[:actor])

      socket
      |> DocumentDetail.assign_detail(detail, :selected_refund_receipt, receipt)
      |> assign(
        :page_title,
        "Refund Receipt • #{receipt.document_number || truncate_id(receipt.id)}"
      )
      |> assign(:refund_customer, customer)
      |> DocumentDetail.assign_lines(
        detail,
        receipt,
        :detail_line_items,
        :refund_receipt_detail_calculation
      )
    else
      {:error, _} ->
        socket
        |> assign(:page_title, "Refund Receipts")
        |> assign(:selected_refund_receipt, nil)
        |> assign(:detail_line_items, [])
        |> assign(:refund_receipt_detail_calculation, nil)
    end
  end

  def load_refund_receipt_for_edit(socket, receipt_id) do
    tenant = socket.assigns.tenant

    case Procurement.get_canonical_refund_receipt(receipt_id,
           tenant: tenant.id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, receipt} ->
        form_data = %{
          "document_number" => receipt.document_number,
          "currency" => receipt.currency,
          "status" => to_string(receipt.status),
          "customer_id" => receipt.customer_id,
          "reason" => receipt.reason,
          "refund_date" =>
            if(receipt.refund_date || receipt.document_date,
              do: Calendar.strftime(receipt.refund_date || receipt.document_date, "%Y-%m-%d"),
              else: ""
            ),
          "payment_id" => receipt.payment_id,
          "charge_id" => receipt.charge_id
        }

        line_items =
          DocumentLineItems.load_for_edit(receipt.id, tenant.id,
            empty_line_fun: &new_refund_line/0
          )
          |> ensure_form_line_identities()

        socket
        |> assign(:form, to_form(form_data))
        |> assign(:selected_refund_receipt, receipt)
        |> assign(:selected_id, receipt_id)
        |> assign(:form_mode, :edit)
        |> assign(:line_items, line_items)

      {:error, _} ->
        socket
        |> put_flash(:error, "Refund receipt not found")
        |> push_navigate(to: ~p"/refund-receipts")
    end
  end

  defdelegate load_form_customers(socket), to: DocumentFormHelpers

  defp load_customers_for_receipts(receipts, tenant_id, actor) do
    customer_ids =
      receipts
      |> Enum.map(& &1.customer_id)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    if customer_ids == [] do
      %{}
    else
      Backfill.Resources.Finance.Customer
      |> Query.for_read(:read, %{}, actor: actor, tenant: tenant_id)
      |> Query.filter(id in ^customer_ids)
      |> Ash.read!()
      |> Map.new(&{&1.id, &1})
    end
  end

  defp group_receipts(receipts, "status") do
    Enum.group_by(receipts, &to_string(&1.status))
  end

  defp group_receipts(receipts, "reason") do
    Enum.group_by(receipts, &(&1.reason || "Unknown"))
  end

  defp group_receipts(receipts, _), do: %{"All" => receipts}

  def new_refund_line(index \\ 0) do
    LineItemsEditor.initial_line_item(index)
    |> Map.put("line_ref", Ecto.UUID.generate())
  end

  def ensure_form_line_identities(lines) do
    Enum.map(lines, fn line ->
      line_key = line["line_key"] || line["line_ref"] || Ecto.UUID.generate()

      line
      |> Map.put("line_key", line_key)
      |> Map.put("line_ref", line_key)
    end)
  end
end
