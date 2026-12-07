# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.CurrencyResolution do
  @moduledoc "Fail-closed guard for functional-currency ledger readers."

  import Ecto.Query, only: [from: 2]

  alias Backfill.Ledger.UnresolvedCurrencyError
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{JournalEntry, JournalEntryLine}

  @gl_statuses [:posted, :pending_reversal, :reversed]

  @spec ensure_resolved!(Ecto.UUID.t(), Date.t() | nil, Date.t()) :: :ok
  def ensure_resolved!(tenant_id, start_date \\ nil, end_date) do
    Repo.with_tenant(tenant_id, fn ->
      ensure_resolved_in_context!(tenant_id, start_date, end_date)
    end)
  end

  defp ensure_resolved_in_context!(tenant_id, start_date, end_date) do
    query =
      from(e in JournalEntry,
        join: l in JournalEntryLine,
        on: l.journal_entry_id == e.id and l.tenant_id == ^tenant_id,
        where: e.tenant_id == ^tenant_id,
        where: e.status in ^@gl_statuses,
        where: e.entry_date <= ^end_date,
        where:
          fragment(
            """
            ? IS NULL OR ? NOT IN ('complete', 'not_required') OR
            ? IS NULL OR ? IS NULL OR
            (? IS NOT NULL AND ? IS NULL) OR
            (? IS NOT NULL AND ? IS NULL)
            """,
            e.currency_conversion_status,
            e.currency_conversion_status,
            e.functional_currency,
            l.functional_currency,
            l.debit_amount,
            l.functional_debit_amount,
            l.credit_amount,
            l.functional_credit_amount
          ),
        select: e.id
      )

    query =
      if start_date do
        from(e in query, where: e.entry_date >= ^start_date)
      else
        query
      end

    if Repo.exists?(query) do
      count_query = Ecto.Query.exclude(query, :select)
      entry_count = Repo.one(from(e in count_query, select: count(e.id, :distinct)))

      Backfill.Telemetry.currency_event(:legacy_unresolved_journal_entry, %{
        tenant_id: tenant_id,
        start_date: start_date,
        end_date: end_date,
        entry_count: entry_count
      })

      raise UnresolvedCurrencyError,
        tenant_id: tenant_id,
        start_date: start_date,
        end_date: end_date,
        entry_count: entry_count
    else
      :ok
    end
  end
end
