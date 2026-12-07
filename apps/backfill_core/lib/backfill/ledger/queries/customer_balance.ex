# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Queries.CustomerBalance do
  @moduledoc """
  Query helpers for per-customer AR balance.

  Uses the denormalized `balance_due` field on invoices and `amount_remaining`
  on credit memos for efficient customer balance queries.
  """

  import Ecto.Query, only: [from: 2]

  alias Backfill.Ledger.Queries.CounterpartyBalances
  alias Backfill.Repo
  alias Backfill.Resources.Finance.CreditMemo
  alias Backfill.Resources.Finance.Invoice

  @doc """
  Returns balances in `totals_by_currency`. Scalar totals are nil when more than
  one transaction currency is present; amounts are never implicitly converted.
  """
  @spec balance(binary(), binary()) :: map()
  def balance(tenant_id, customer_id) do
    Repo.with_tenant(tenant_id, fn ->
      CounterpartyBalances.summarize(
        invoice_summary(tenant_id, customer_id),
        unapplied_credit_total(tenant_id, customer_id),
        :total_invoiced
      )
    end)
  end

  @doc """
  Returns open invoices for a customer, sorted by document_date ascending.
  """
  @spec open_invoices(binary(), binary()) :: [map()]
  def open_invoices(tenant_id, customer_id) do
    Repo.with_tenant(tenant_id, fn ->
      from(i in Invoice,
        where: i.tenant_id == ^tenant_id,
        where: i.customer_id == ^customer_id,
        where:
          i.approval_status == ^:approved and i.payment_status in ^[:unpaid, :partially_paid],
        select: %{
          id: i.id,
          document_number: i.document_number,
          document_date: i.document_date,
          total_amount: i.total_amount,
          amount_paid: i.amount_paid,
          balance_due: i.balance_due,
          approval_status: i.approval_status,
          payment_status: i.payment_status,
          currency: i.currency
        },
        order_by: [asc: i.document_date]
      )
      |> Repo.all()
    end)
  end

  @doc """
  Returns unapplied credit memos for a customer (amount_remaining > 0, not void).
  """
  @spec unapplied_credits(binary(), binary()) :: [map()]
  def unapplied_credits(tenant_id, customer_id) do
    Repo.with_tenant(tenant_id, fn ->
      from(cm in CreditMemo,
        where: cm.tenant_id == ^tenant_id,
        where: cm.customer_id == ^customer_id,
        where: cm.approval_status != :void and cm.application_status != :applied,
        where: cm.amount_remaining > 0,
        select: %{
          id: cm.id,
          document_number: cm.document_number,
          total_amount: cm.total_amount,
          amount_applied: cm.amount_applied,
          amount_remaining: cm.amount_remaining,
          approval_status: cm.approval_status,
          application_status: cm.application_status,
          currency: cm.currency,
          issued_at: cm.issued_at
        },
        order_by: [asc: cm.issued_at]
      )
      |> Repo.all()
    end)
  end

  @doc """
  Returns the count of open invoices for a customer.
  """
  @spec open_invoice_count(binary(), binary()) :: non_neg_integer()
  def open_invoice_count(tenant_id, customer_id) do
    Repo.with_tenant(tenant_id, fn ->
      from(i in Invoice,
        where: i.tenant_id == ^tenant_id,
        where: i.customer_id == ^customer_id,
        where:
          i.approval_status == ^:approved and i.payment_status in ^[:unpaid, :partially_paid],
        select: count(i.id)
      )
      |> Repo.one()
    end)
  end

  # Private helpers

  defp invoice_summary(tenant_id, customer_id) do
    from(i in Invoice,
      where: i.tenant_id == ^tenant_id,
      where: i.customer_id == ^customer_id,
      group_by: i.currency,
      select: %{
        currency: i.currency,
        total_invoiced: sum(i.total_amount),
        total_paid: sum(i.amount_paid),
        balance_due:
          sum(
            fragment(
              "CASE WHEN ? = 'approved' AND ? IN ('unpaid', 'partially_paid') THEN ? ELSE 0 END",
              i.approval_status,
              i.payment_status,
              i.balance_due
            )
          )
      }
    )
    |> Repo.all()
  end

  defp unapplied_credit_total(tenant_id, customer_id) do
    from(cm in CreditMemo,
      where: cm.tenant_id == ^tenant_id,
      where: cm.customer_id == ^customer_id,
      where: cm.approval_status != :void and cm.application_status != :applied,
      where: cm.amount_remaining > 0,
      group_by: cm.currency,
      select: %{currency: cm.currency, unapplied_credits: sum(cm.amount_remaining)}
    )
    |> Repo.all()
  end
end
