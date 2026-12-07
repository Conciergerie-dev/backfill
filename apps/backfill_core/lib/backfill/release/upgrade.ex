# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.Upgrade do
  @moduledoc """
  Comparable accounting evidence for a stopped installation before and after migration.

  The operations bundle loads this same source into both release images. Keep its
  dependencies limited to the existing repository, SQL adapter, and canonical JSON
  encoder. Explicit projections exclude migration bookkeeping and unrelated schema
  additions. Changing the evidence contract requires a new format version and
  qualification against every declared upgrade origin.
  """

  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.Release.Recovery
  alias Ecto.Adapters.SQL

  @projections [
    tenants: """
    SELECT id::text, name, slug, functional_currency, currency_capability
    FROM tenants ORDER BY id
    """,
    accounts: """
    SELECT id::text, tenant_id::text, source_system, source_id, connection_id::text,
           name, code, type, sub_type, active, slot, parent_account_id::text
    FROM finance_accounts ORDER BY tenant_id, id
    """,
    journals: """
    SELECT id::text, tenant_id::text, source_system, source_id, connection_id::text,
           entry_date, entry_number, document_date, effective_date, posting_period,
           status, approval_status, memo, reverses_entry_id::text, currency, functional_currency,
           primary_transaction_currency, currency_conversion_status,
           rate_date, rate_provenance, currency_schema_version, lineage_kind, lineage_key,
           canonical_document_id::text, canonical_document_version_id::text,
           policy_id::text, approval_set_id::text, dimensions
    FROM finance_journal_entries ORDER BY tenant_id, id
    """,
    journal_lines: """
    SELECT id::text, tenant_id::text, journal_entry_id::text, line_number,
           account_id::text, account_code, debit_amount, credit_amount, transaction_currency,
           transaction_debit_amount, transaction_credit_amount, functional_currency,
           functional_debit_amount, functional_credit_amount, exchange_rate,
           exchange_rate_date, exchange_rate_source, exchange_rate_metadata, valuation_basis,
           class_id::text, location_id::text, source_version_id::text,
           source_line_id, dimensions, memo
    FROM finance_journal_entry_lines ORDER BY tenant_id, journal_entry_id, id
    """,
    attachments: """
    SELECT id::text, tenant_id::text, record_type, record_id::text, kind,
           filename, content_type, byte_size, storage_path, uploaded_by::text
    FROM attachments ORDER BY tenant_id, id
    """,
    uploads: """
    SELECT id::text, tenant_id::text, filename, content_type, byte_size, sha256,
           status, storage_path, import_job_id::text
    FROM uploads ORDER BY tenant_id, id
    """,
    connector_cursors: """
    SELECT id::text, tenant_id::text, connector, connection_id, stream,
           cursor_value, last_synced_at, state
    FROM tenant_sync_cursors ORDER BY tenant_id, id
    """
  ]

  @balances """
  WITH balances AS (
    SELECT l.tenant_id, l.account_id, l.functional_currency,
           SUM(l.functional_debit_amount) AS debits,
           SUM(l.functional_credit_amount) AS credits
    FROM finance_journal_entry_lines l
    JOIN finance_journal_entries e
      ON e.id = l.journal_entry_id AND e.tenant_id = l.tenant_id
    WHERE e.entry_date <= $1::date
      AND e.status IN ('posted', 'pending_reversal', 'reversed')
    GROUP BY l.tenant_id, l.account_id, l.functional_currency
  )
  SELECT a.tenant_id::text AS tenant_id, a.id::text AS account_id,
         COALESCE(b.functional_currency, t.functional_currency) AS functional_currency,
         COALESCE(b.debits, 0) AS debits, COALESCE(b.credits, 0) AS credits
  FROM finance_accounts a
  JOIN tenants t ON t.id = a.tenant_id
  LEFT JOIN balances b ON b.tenant_id = a.tenant_id AND b.account_id = a.id
  ORDER BY a.tenant_id, a.id, b.functional_currency
  """

  @doc "Reads the required fixed accounting cutoff; never silently substitutes today's date."
  def cutoff! do
    value = System.get_env("BACKFILL_UPGRADE_CUTOFF")

    case value && Date.from_iso8601(value) do
      {:ok, date} -> date
      _ -> raise ArgumentError, "BACKFILL_UPGRADE_CUTOFF must be an ISO date (YYYY-MM-DD)"
    end
  end

  @doc "Writes canonical comparison evidence to the operator-selected private report path."
  def write!(repo, %Date{} = cutoff) do
    path = System.get_env("BACKFILL_UPGRADE_REPORT")

    unless is_binary(path) and Path.type(path) == :absolute do
      raise ArgumentError, "BACKFILL_UPGRADE_REPORT must be an absolute file path"
    end

    report = snapshot!(repo, cutoff)

    File.open!(path, [:write, :exclusive], fn file ->
      File.chmod!(path, 0o600)
      :ok = IO.binwrite(file, CanonicalJSON.encode!(report))
    end)

    report
  end

  @doc "Reads all tenants with maintenance credentials, without starting jobs or providers."
  def snapshot!(repo, %Date{} = cutoff) do
    {:ok, report} =
      repo.transaction(
        fn ->
          SQL.query!(repo, "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY", [])
          SQL.query!(repo, "SET LOCAL row_security = off", [])
          decrypted = Recovery.verify_credentials!(repo)

          fingerprints =
            Map.new(@projections, fn {name, query} -> {name, fingerprint(repo, query)} end)

          balances = SQL.query!(repo, @balances, [cutoff])

          %{
            format_version: 1,
            cutoff: Date.to_iso8601(cutoff),
            decrypted: decrypted,
            fingerprints: fingerprints,
            balances: Enum.map(balances.rows, &Map.new(Enum.zip(balances.columns, &1)))
          }
        end,
        timeout: :infinity
      )

    report
  end

  defp fingerprint(repo, query) do
    {count, hash} =
      repo
      |> SQL.stream(query, [], max_rows: 500)
      |> Enum.reduce({0, :crypto.hash_init(:sha256)}, fn batch, {count, hash} ->
        hash =
          Enum.reduce(batch.rows, hash, fn row, hash ->
            :crypto.hash_update(hash, [CanonicalJSON.encode!(row), <<0>>])
          end)

        {count + batch.num_rows, hash}
      end)

    %{rows: count, sha256: hash |> :crypto.hash_final() |> Base.encode16(case: :lower)}
  end
end
