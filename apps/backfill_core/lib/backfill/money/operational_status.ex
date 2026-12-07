# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.OperationalStatus do
  @moduledoc "Summarizes a tenant's currency events, quarantines, FX postings, and revaluations."

  alias Backfill.Repo

  @spec load(String.t()) :: map()
  def load(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      %{
        events: event_counts(tenant_id),
        quarantined_foreign_documents: scalar(tenant_id, quarantine_sql()),
        unresolved_legacy_entries: scalar(tenant_id, legacy_sql()),
        fx_postings: scalar(tenant_id, fx_postings_sql()),
        revaluation_runs: revaluation_counts(tenant_id)
      }
    end)
  end

  defp event_counts(tenant_id) do
    rows(
      tenant_id,
      """
      SELECT event_type, COALESCE(currency, '—'), COALESCE(reason, '—'), COUNT(*)
      FROM currency_operational_events
      WHERE tenant_id = $1::uuid
        AND occurred_at >= NOW() - INTERVAL '30 days'
      GROUP BY event_type, currency, reason
      ORDER BY COUNT(*) DESC, event_type, currency, reason
      """
    )
    |> Enum.map(fn [event_type, currency, reason, count] ->
      %{event_type: event_type, currency: currency, reason: reason, count: count}
    end)
  end

  defp revaluation_counts(tenant_id) do
    rows(
      tenant_id,
      """
      SELECT status, transaction_currency, COUNT(*)
      FROM finance_fx_revaluation_runs
      WHERE tenant_id = $1::uuid
      GROUP BY status, transaction_currency
      ORDER BY status, transaction_currency
      """
    )
    |> Enum.map(fn [status, currency, count] ->
      %{status: status, currency: currency, count: count}
    end)
  end

  defp quarantine_sql do
    """
    SELECT COUNT(*)
    FROM quarantine_records
    WHERE tenant_id = $1::uuid
      AND status IN ('open', 'investigating')
      AND (
        reason IN ('missing_rate', 'stale_rate', 'unsupported_currency')
        OR details->>'currency' IS NOT NULL
        OR payload->>'currency' IS NOT NULL
      )
    """
  end

  defp legacy_sql do
    """
    SELECT COUNT(*)
    FROM finance_journal_entries
    WHERE tenant_id = $1::uuid
      AND currency_conversion_status = 'legacy_unresolved'
    """
  end

  defp fx_postings_sql do
    """
    SELECT COUNT(DISTINCT line.journal_entry_id)
    FROM finance_journal_entry_lines AS line
    JOIN finance_accounts AS account
      ON account.id = line.account_id
     AND account.tenant_id = line.tenant_id
    WHERE line.tenant_id = $1::uuid
      AND account.slot IN (
        'realized_fx_gain', 'realized_fx_loss',
        'unrealized_fx_gain', 'unrealized_fx_loss'
      )
    """
  end

  defp scalar(tenant_id, sql) do
    case Repo.query(sql, [Ecto.UUID.dump!(tenant_id)]) do
      {:ok, %{rows: [[value]]}} -> value
      _result -> 0
    end
  end

  defp rows(tenant_id, sql) do
    case Repo.query(sql, [Ecto.UUID.dump!(tenant_id)]) do
      {:ok, %{rows: rows}} -> rows
      _result -> []
    end
  end
end
