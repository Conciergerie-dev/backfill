# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.FxExposures do
  @moduledoc """
  Reconciles open foreign monetary balances from posted journal snapshots.

  The initial eligibility boundary is AR, AP, and GL accounts linked to an active
  foreign-currency bank account. Inventory, fixed assets, equity, deferred revenue,
  and other non-monetary accounts are excluded.
  """

  import Ecto.Query, only: [from: 2]

  alias Backfill.Repo
  alias Backfill.Resources.Finance.{Account, BankAccount, JournalEntry, JournalEntryLine}
  alias Backfill.TenantContext

  @gl_statuses [:posted, :pending_reversal, :reversed]

  @spec list(String.t(), Date.t(), String.t()) :: [map()]
  def list(tenant_id, %Date{} = as_of, functional_currency) do
    TenantContext.with(tenant_id, fn ->
      query(tenant_id, as_of, functional_currency)
      |> Repo.all()
      |> Enum.map(&normalize_row/1)
    end)
  end

  @doc "Returns the exact posted source rows contributing to one exposure balance."
  @spec source_rows(String.t(), Date.t(), map()) :: [map()]
  def source_rows(tenant_id, %Date{} = as_of, exposure) when is_map(exposure) do
    account_id = Map.fetch!(exposure, :account_id)
    transaction_currency = Map.fetch!(exposure, :transaction_currency)
    exposure_reference = Map.fetch!(exposure, :exposure_reference)

    TenantContext.with(tenant_id, fn ->
      from(l in JournalEntryLine,
        join: e in JournalEntry,
        on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
        where: l.tenant_id == ^tenant_id,
        where: l.account_id == ^account_id,
        where: l.transaction_currency == ^transaction_currency,
        where: e.status in ^@gl_statuses,
        where: e.entry_date <= ^as_of,
        where: is_nil(l.valuation_basis) or l.valuation_basis != :closing,
        where:
          fragment(
            "COALESCE(?->>'exposure_reference', ?->>'invoice_id', ?->>'bill_id', ?::text, ?::text) = ?",
            l.dimensions,
            l.dimensions,
            l.dimensions,
            e.canonical_document_id,
            l.account_id,
            ^exposure_reference
          ),
        order_by: [asc: e.entry_date, asc: e.id, asc: l.line_number, asc: l.id],
        select: %{
          journal_entry_id: e.id,
          journal_entry_status: e.status,
          journal_entry_date: e.entry_date,
          canonical_document_id: e.canonical_document_id,
          canonical_document_version_id: e.canonical_document_version_id,
          journal_entry_updated_at: e.updated_at,
          line_id: l.id,
          line_number: l.line_number,
          account_id: l.account_id,
          transaction_currency: l.transaction_currency,
          transaction_debit_amount: l.transaction_debit_amount,
          transaction_credit_amount: l.transaction_credit_amount,
          functional_currency: l.functional_currency,
          functional_debit_amount: l.functional_debit_amount,
          functional_credit_amount: l.functional_credit_amount,
          exchange_rate: l.exchange_rate,
          exchange_rate_date: l.exchange_rate_date,
          exchange_rate_source: l.exchange_rate_source,
          exchange_rate_metadata: l.exchange_rate_metadata,
          valuation_basis: l.valuation_basis,
          dimensions: l.dimensions,
          line_updated_at: l.updated_at
        }
      )
      |> Repo.all()
    end)
  end

  defp query(tenant_id, as_of, functional_currency) do
    from(l in JournalEntryLine,
      join: e in JournalEntry,
      on: e.id == l.journal_entry_id and e.tenant_id == ^tenant_id,
      join: a in Account,
      on: a.id == l.account_id and a.tenant_id == ^tenant_id,
      left_join: b in BankAccount,
      on:
        b.gl_account_id == a.id and b.tenant_id == ^tenant_id and b.status == :active and
          b.currency == l.transaction_currency,
      where: l.tenant_id == ^tenant_id,
      where: e.status in ^@gl_statuses,
      where: e.entry_date <= ^as_of,
      where: is_nil(l.valuation_basis) or l.valuation_basis != :closing,
      where: not is_nil(l.transaction_currency),
      where: not is_nil(l.functional_currency),
      where: l.transaction_currency != ^functional_currency,
      where: a.slot in ["ar", "ap"] or not is_nil(b.id),
      group_by: [
        l.account_id,
        a.code,
        a.name,
        a.slot,
        l.transaction_currency,
        l.functional_currency,
        fragment(
          "COALESCE(?->>'exposure_reference', ?->>'invoice_id', ?->>'bill_id', ?::text, ?::text)",
          l.dimensions,
          l.dimensions,
          l.dimensions,
          e.canonical_document_id,
          l.account_id
        )
      ],
      having:
        fragment(
          "COALESCE(SUM(COALESCE(?, 0) - COALESCE(?, 0)), 0) <> 0",
          l.transaction_debit_amount,
          l.transaction_credit_amount
        ),
      select: %{
        account_id: l.account_id,
        account_code: a.code,
        account_name: a.name,
        account_slot: a.slot,
        exposure_reference:
          fragment(
            "COALESCE(?->>'exposure_reference', ?->>'invoice_id', ?->>'bill_id', ?::text, ?::text)",
            l.dimensions,
            l.dimensions,
            l.dimensions,
            e.canonical_document_id,
            l.account_id
          ),
        transaction_currency: l.transaction_currency,
        functional_currency: l.functional_currency,
        native_balance:
          fragment(
            "COALESCE(SUM(COALESCE(?, 0) - COALESCE(?, 0)), 0)",
            l.transaction_debit_amount,
            l.transaction_credit_amount
          ),
        functional_carrying_amount:
          fragment(
            "COALESCE(SUM(COALESCE(?, 0) - COALESCE(?, 0)), 0)",
            l.functional_debit_amount,
            l.functional_credit_amount
          ),
        exposure_type:
          fragment(
            "CASE WHEN ? = 'ar' THEN 'accounts_receivable' WHEN ? = 'ap' THEN 'accounts_payable' ELSE 'bank' END",
            a.slot,
            a.slot
          )
      }
    )
  end

  defp normalize_row(row) do
    Map.update!(row, :exposure_type, fn
      "accounts_receivable" -> :accounts_receivable
      "accounts_payable" -> :accounts_payable
      "bank" -> :bank
    end)
  end
end
