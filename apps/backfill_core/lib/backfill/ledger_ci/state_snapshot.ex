# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.StateSnapshot do
  @moduledoc """
  Loads one tenant's complete ledger and lifecycle state for certification.

  Posted and reversed entries remain on the financial plane so real reversal
  accounting cancels the original posting. Active drafts are carried on the
  proposed plane. All rows remain in the invariant input so orphan, duplicate,
  legacy, and bypassed workflow lineage fails closed rather than disappearing.
  """

  alias Backfill.Domains.Ledger
  alias Backfill.Ledger.Reports.CashFlowStatement
  alias Backfill.LedgerCI.{LedgerState, SemanticHash}
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.Resources.{PolicyRun, QuarantineRecord}
  alias Backfill.Tenants

  require Ash.Query

  @financial_statuses [:posted, :reversed, :pending_reversal]
  @proposed_statuses [:draft]
  @covered_run_statuses [:completed, :pending_reversal]

  @doc "Captures comparator and invariant inputs from the current transaction snapshot."
  @spec capture(Ecto.UUID.t()) :: map()
  def capture(tenant_id) do
    {:ok, tenant} = Tenants.get_tenant(tenant_id)

    runs =
      PolicyRun
      |> Ash.Query.sort(inserted_at: :asc, id: :asc)
      |> Ash.read!(tenant: tenant_id, authorize?: false)

    entries =
      JournalEntry
      |> Ash.Query.load(:lines)
      |> Ash.Query.sort(inserted_at: :asc, id: :asc)
      |> Ash.read!(tenant: tenant_id, authorize?: false)

    quarantines =
      QuarantineRecord
      |> Ash.Query.sort(inserted_at: :asc, id: :asc)
      |> Ash.read!(tenant: tenant_id, authorize?: false)

    cash_flow_overrides = cash_flow_overrides(tenant.calculation_settings)

    accounts =
      Ledger.list_canonical_accounts!(tenant: tenant_id, authorize?: false)
      |> Map.new(fn account ->
        descriptor = %{
          id: account.id,
          account_id: account.id,
          name: account.name,
          type: account.type,
          sub_type: account.sub_type,
          slot: account.slot
        }

        classification = CashFlowStatement.classify_account(descriptor, cash_flow_overrides)

        {account.id,
         Map.merge(descriptor, %{
           cash_flow_classification: classification,
           cash_flow_override?: Map.has_key?(cash_flow_overrides, account.id)
         })}
      end)

    semantic_entries = semantic_entries(entries, runs)
    financial_entries = select_semantic_entries(semantic_entries, @financial_statuses)
    proposed_entries = select_semantic_entries(semantic_entries, @proposed_statuses)
    coverage = coverage(runs)
    quarantine_snapshot = Enum.map(quarantines, &quarantine/1)

    state =
      LedgerState.new(
        financial_entries: financial_entries,
        proposed_entries: proposed_entries,
        policy_outcomes: Enum.map(runs, &policy_outcome/1),
        quarantines: quarantine_snapshot,
        accounts: accounts,
        manifests: manifest_hashes(runs),
        period_lock: %{
          books_closed_through: tenant.books_closed_through,
          closing_date_enforcement: tenant.closing_date_enforcement
        }
      )

    %{
      state: state,
      entries: entries,
      policy_runs: runs,
      empty_policy_run_ids: empty_policy_run_ids(runs),
      policy_coverage: coverage,
      quarantines: quarantine_snapshot,
      accounting_equation_control_points: [
        accounting_equation_control_point(financial_entries, accounts, tenant.functional_currency)
      ]
    }
  end

  defp semantic_entries(entries, runs) do
    runs_by_id = Map.new(runs, &{&1.id, &1})
    entries_by_id = Map.new(entries, &{&1.id, &1})

    Enum.map(entries, fn entry ->
      semantic =
        case Map.get(runs_by_id, entry.policy_id) do
          %PolicyRun{} = run ->
            SemanticHash.from_journal_entry(entry, run,
              reversal_of: reversal_lineage(entry, entries_by_id, runs_by_id)
            )

          nil ->
            explicit_lineage_entry(entry)
        end

      semantic
      |> Map.put(:journal_entry_id, entry.id)
      |> Map.put(:status, entry.status)
      |> Map.put(:approval_status, entry.approval_status)
      |> Map.put(:posting_mode, posting_mode(entry, runs_by_id))
    end)
  end

  defp reversal_lineage(%{reverses_entry_id: nil}, _entries_by_id, _runs_by_id), do: nil

  defp reversal_lineage(entry, entries_by_id, runs_by_id) do
    case Map.fetch(entries_by_id, entry.reverses_entry_id) do
      {:ok, original} ->
        case Map.fetch(runs_by_id, original.policy_id) do
          {:ok, original_run} ->
            %{
              document_id: original_run.canonical_document_id,
              document_version_id: original_run.canonical_document_version_id,
              policy_id: original_run.policy_id
            }

          :error ->
            explicit_lineage_entry(original).lineage
        end

      :error ->
        missing = "missing-reversal-entry:#{entry.reverses_entry_id}"
        %{document_id: missing, document_version_id: missing, policy_id: missing}
    end
  end

  defp explicit_lineage_entry(entry) do
    lineage_key = entry.lineage_key || "legacy-unclassified:#{entry.id}"

    %{
      lineage: %{
        document_id: entry.canonical_document_id || lineage_key,
        document_version_id: entry.canonical_document_version_id || lineage_key,
        policy_id: "#{entry.lineage_kind}:#{lineage_key}"
      },
      effective_date: entry.effective_date || entry.entry_date,
      posting_period: entry.posting_period,
      functional_currency: entry.functional_currency,
      primary_transaction_currency: entry.primary_transaction_currency || entry.currency,
      rate_date: entry.rate_date,
      rate_provenance: entry.rate_provenance || %{},
      currency_conversion_status: entry.currency_conversion_status,
      dimensions: entry.dimensions || %{},
      lines: entry.lines
    }
  end

  defp posting_mode(entry, runs_by_id) do
    case Map.get(runs_by_id, entry.policy_id) do
      nil -> nil
      run -> run.posting_mode
    end
  end

  defp select_semantic_entries(entries, statuses) do
    Enum.filter(entries, &(&1.status in statuses))
  end

  defp policy_outcome(run) do
    %{
      document_id: run.canonical_document_id,
      document_version_id: run.canonical_document_version_id,
      policy_id: run.policy_id,
      outcome: run.status,
      posting_mode: run.posting_mode,
      journal_entry_lineage: %{
        document_id: run.canonical_document_id,
        document_version_id: run.canonical_document_version_id,
        policy_id: run.policy_id
      }
    }
  end

  defp coverage(runs) do
    runs
    |> Enum.filter(&(&1.status in @covered_run_statuses))
    |> Enum.map(fn run ->
      %{
        tenant_id: run.tenant_id,
        document_id: run.canonical_document_id,
        document_version_id: run.canonical_document_version_id,
        policy_id: run.policy_id
      }
    end)
  end

  defp quarantine(record) do
    %{
      workflow: record.workflow,
      reason: record.reason,
      payload_hash: record.payload_hash,
      status: record.status,
      occurrence_count: record.occurrence_count
    }
  end

  defp manifest_hashes(runs) do
    runs
    |> Enum.map(& &1.manifest_hash)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp cash_flow_overrides(%{} = calculation_settings) do
    Map.get(calculation_settings, "cash_flow_account_classifications") ||
      Map.get(calculation_settings, :cash_flow_account_classifications) ||
      %{}
  end

  defp cash_flow_overrides(_calculation_settings), do: %{}

  defp empty_policy_run_ids(runs) do
    runs
    |> Enum.filter(&(&1.status == :completed and is_nil(&1.journal_entry_id)))
    |> Enum.map(& &1.id)
  end

  defp accounting_equation_control_point(entries, accounts, currency) do
    balances =
      Enum.reduce(entries, %{}, fn entry, acc ->
        Enum.reduce(entry.lines, acc, fn line, line_acc ->
          signed = signed_line_amount!(line)
          Map.update(line_acc, line.account_id, signed, &Decimal.add(&1, signed))
        end)
      end)

    totals =
      Enum.reduce(balances, %{assets: zero(), liabilities: zero(), equity: zero()}, fn
        {account_id, balance}, totals ->
          account = Map.fetch!(accounts, account_id)

          case to_string(account.type) do
            "asset" ->
              Map.update!(totals, :assets, &Decimal.add(&1, balance))

            "liability" ->
              Map.update!(totals, :liabilities, &Decimal.sub(&1, balance))

            "equity" ->
              Map.update!(totals, :equity, &Decimal.sub(&1, balance))

            type when type in ["revenue", "income"] ->
              Map.update!(totals, :equity, &Decimal.sub(&1, balance))

            "expense" ->
              Map.update!(totals, :equity, &Decimal.sub(&1, balance))

            _other ->
              totals
          end
      end)

    %{
      name: "candidate_ledger",
      currency: currency,
      assets: totals.assets,
      liabilities: totals.liabilities,
      equity: totals.equity
    }
  end

  defp signed_line_amount!(line) do
    debit = line.functional_debit_amount || line.debit_amount
    credit = line.functional_credit_amount || line.credit_amount

    case {debit, credit} do
      {nil, nil} ->
        {:ok, amount} = Decimal.cast(Map.get(line, :amount))
        if debit_line?(line), do: amount, else: Decimal.negate(amount)

      {debit, credit} ->
        {:ok, debit} = Decimal.cast(debit || 0)
        {:ok, credit} = Decimal.cast(credit || 0)
        Decimal.sub(debit, credit)
    end
  end

  defp debit_line?(line) do
    cond do
      Map.get(line, :direction) in [:debit, "debit"] -> true
      not is_nil(Map.get(line, :functional_debit_amount)) -> true
      not is_nil(Map.get(line, :debit_amount)) -> true
      true -> false
    end
  end

  defp zero, do: Decimal.new(0)
end
