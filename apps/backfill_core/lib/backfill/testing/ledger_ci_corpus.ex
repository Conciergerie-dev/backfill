# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.LedgerCICorpus do
  @moduledoc """
  Builds deterministic LedgerCI corpora and verifies policy replay stability.

  Corpora use fixed source identifiers, dates, amounts, and dimensions. Generated
  database UUIDs are intentionally not fixture inputs; the replay check retains
  canonical documents and versions while rebuilding only derived policy output.

  This module is guarded by `Backfill.Testing.Environment` because replay
  verification deletes and rebuilds derived output for its scenario tenant.
  """

  import Ecto.Query

  alias Backfill.Domains.Document
  alias Backfill.LedgerCI.SemanticHash
  alias Backfill.Policies.Engine
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, PolicyRun}
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.TenantContext
  alias Backfill.Testing.{Environment, LedgerCIPlannerEquivalence, Runner, Scenario}

  @clock ~U[2026-06-30 12:00:00Z]
  @pair_counts %{small: 1, medium: 10, large: 50}
  @sizes [:small, :medium, :large]

  @type size :: :small | :medium | :large

  @spec sizes() :: [size()]
  def sizes, do: @sizes

  @spec scenario(size() | String.t()) :: Scenario.t()
  def scenario(size) do
    size = normalize_size!(size)
    data = scenario_data(size)

    %Scenario{
      id: data["id"],
      description: data["description"],
      clock: @clock,
      data: data,
      hash: Scenario.hash(data),
      source_path: "generated://ledger-ci/#{size}/scenario.yml",
      tags: data["tags"]
    }
  end

  @doc "Runs a corpus through real workflows, rebuilds policy output, and compares semantic hashes."
  @spec verify(size() | String.t(), keyword()) ::
          {:ok, Runner.run_result()}
          | {:error, term(), Runner.run_result()}
  def verify(size, opts \\ []) do
    Environment.ensure_allowed!()

    case Runner.run(scenario(size), opts) do
      {:ok, result} ->
        tenant_id = result.context.tenant.id

        with {:ok, equivalence} <- LedgerCIPlannerEquivalence.verify(tenant_id),
             {:ok, replay} <- replay_twice(tenant_id) do
          {:ok, Map.put(result, :ledger_ci, Map.put(replay, :planner_equivalence, equivalence))}
        else
          {:error, reason, evidence} ->
            {:error, reason, Map.put(result, :ledger_ci, evidence)}
        end

      {:error, _reason, _result} = error ->
        error
    end
  end

  @doc "Returns deterministic fixture counts without provisioning a database."
  @spec fixture_counts(size() | String.t()) :: map()
  def fixture_counts(size) do
    pair_count = Map.fetch!(@pair_counts, normalize_size!(size))

    %{
      invoice_corrections: 1,
      expense_corrections: 1,
      partial_payments: 1,
      dimensioned_expenses: pair_count + 1,
      additional_invoices: pair_count,
      expected_quarantines: 1,
      closed_periods: 1,
      closed_period_rejections: 1,
      foreign_currency_documents: 1,
      tombstones: 1,
      canonical_versions: pair_count * 2 + 7
    }
  end

  defp replay_twice(tenant_id) do
    before_entries = semantic_entries(tenant_id)
    before_hash = SemanticHash.hash(before_entries)
    version_ids = ordered_version_ids(tenant_id)
    deleted = clear_derived_output(tenant_id)

    case replay_versions(tenant_id, version_ids) do
      {:ok, summaries} ->
        after_entries = semantic_entries(tenant_id)
        after_hash = SemanticHash.hash(after_entries)

        evidence = %{
          before_hash: before_hash,
          after_hash: after_hash,
          before_entry_count: length(before_entries),
          after_entry_count: length(after_entries),
          deleted: deleted,
          replay_summaries: summaries,
          version_count: length(version_ids)
        }

        if before_hash == after_hash do
          {:ok, evidence}
        else
          {:error, :semantic_replay_mismatch, evidence}
        end

      {:error, reason, summaries} ->
        {:error, reason,
         %{
           before_hash: before_hash,
           before_entry_count: length(before_entries),
           deleted: deleted,
           replay_summaries: summaries,
           version_count: length(version_ids)
         }}
    end
  end

  defp semantic_entries(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      entries =
        JournalEntry
        |> where([entry], entry.tenant_id == ^tenant_id)
        |> Repo.all()
        |> Ash.load!(:lines, tenant: tenant_id, authorize?: false)

      runs_by_id =
        PolicyRun
        |> where([run], run.tenant_id == ^tenant_id)
        |> Repo.all()
        |> Map.new(&{&1.id, &1})

      entries_by_id = Map.new(entries, &{&1.id, &1})

      entries
      |> Enum.reject(&(&1.status == :superseded))
      |> Enum.map(fn entry ->
        policy_run = Map.fetch!(runs_by_id, entry.policy_id)
        opts = reversal_opts(entry, entries_by_id, runs_by_id)
        SemanticHash.from_journal_entry(entry, policy_run, opts)
      end)
    end)
  end

  defp reversal_opts(%{reverses_entry_id: nil}, _entries_by_id, _runs_by_id), do: []

  defp reversal_opts(entry, entries_by_id, runs_by_id) do
    original_entry = Map.fetch!(entries_by_id, entry.reverses_entry_id)
    original_run = Map.fetch!(runs_by_id, original_entry.policy_id)
    [reversal_of: stable_lineage(original_run)]
  end

  defp stable_lineage(policy_run) do
    %{
      document_id: policy_run.canonical_document_id,
      document_version_id: policy_run.canonical_document_version_id,
      policy_id: policy_run.policy_id
    }
  end

  defp ordered_version_ids(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      versions =
        CanonicalVersion
        |> where([version], version.tenant_id == ^tenant_id)
        |> Repo.all()

      versions_by_id = Map.new(versions, &{&1.id, &1})

      versions
      |> Enum.sort_by(fn version -> version_depth(version, versions_by_id) end)
      |> Enum.map(& &1.id)
    end)
  end

  defp version_depth(%{parent_version_id: nil}, _versions_by_id), do: 0

  defp version_depth(%{parent_version_id: parent_id}, versions_by_id) do
    case Map.fetch(versions_by_id, parent_id) do
      {:ok, parent} -> 1 + version_depth(parent, versions_by_id)
      :error -> 0
    end
  end

  defp clear_derived_output(tenant_id) do
    TenantContext.with(tenant_id, fn ->
      {:ok, counts} =
        Repo.transaction(fn ->
          Repo.put_tenant(tenant_id)

          Repo.delete_all(
            from(v in Backfill.Policies.AppliedVoid, where: v.tenant_id == ^tenant_id)
          )

          {journal_entries, _} =
            Repo.delete_all(from(entry in JournalEntry, where: entry.tenant_id == ^tenant_id))

          {policy_runs, _} =
            Repo.delete_all(from(run in PolicyRun, where: run.tenant_id == ^tenant_id))

          %{journal_entries: journal_entries, policy_runs: policy_runs}
        end)

      counts
    end)
  end

  defp replay_versions(tenant_id, version_ids) do
    Enum.reduce_while(version_ids, {:ok, []}, fn version_id, {:ok, summaries} ->
      case replay_version(tenant_id, version_id) do
        {:ok, %{errors: 0} = summary} ->
          {:cont, {:ok, [summary | summaries]}}

        {:ok, summary} ->
          {:halt,
           {:error, {:policy_replay_failed, version_id}, Enum.reverse([summary | summaries])}}

        {:error, reason} ->
          {:halt, {:error, {:policy_replay_failed, version_id, reason}, Enum.reverse(summaries)}}
      end
    end)
    |> case do
      {:ok, summaries} -> {:ok, Enum.reverse(summaries)}
      error -> error
    end
  end

  defp replay_version(tenant_id, version_id) do
    with {:ok, version} <-
           Document.get_canonical_document_version(version_id,
             tenant: tenant_id,
             authorize?: false
           ) do
      replay_loaded_version(version, tenant_id)
    end
  end

  defp replay_loaded_version(%{version_type: :tombstone} = version, _tenant_id) do
    case Engine.run_for_canonical(version) do
      {:ok, {:tombstone_reversed, count}} ->
        {:ok, %{total: 1, completed: 1, skipped: 0, errors: 0, tombstone_reversals: count}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp replay_loaded_version(version, tenant_id) do
    {:ok, %{summary: summary}} =
      Engine.replay_policies(tenant_id, [version.id], force: true)

    {:ok, summary}
  end

  defp scenario_data(size) do
    pair_count = Map.fetch!(@pair_counts, size)

    %{
      "schema_version" => 1,
      "id" => "ledger_ci_#{size}",
      "description" => "Deterministic #{size} LedgerCI replay corpus",
      "clock" => DateTime.to_iso8601(@clock),
      "tags" => ["accounting.ledger_ci", "corpus.#{size}", "determinism.replay"],
      "tenant" => %{
        "name" => "LedgerCI #{String.capitalize(to_string(size))} Corpus",
        "country" => "US",
        "functional_currency" => "USD",
        "currency_capability" => "foreign_posting",
        "posting_mode" => "auto_post",
        "approval_settings" => %{"expense" => true}
      },
      "chart_of_accounts" => %{"template" => "services"},
      "steps" => corpus_steps(pair_count),
      "assertions" => [
        "ledger.balanced",
        "ledger.no_silent_posting_gaps",
        "operations.no_unexpected_quarantine",
        "operations.no_failed_jobs"
      ]
    }
  end

  defp corpus_steps(pair_count) do
    [
      %{
        "use" => "connection.create",
        "as" => "primary_connection",
        "input" => %{
          "connector" => "test",
          "connection_id" => "ledger-ci-corpus-source",
          "label" => "LedgerCI deterministic corpus",
          "enabled" => true,
          "config" => %{}
        }
      },
      %{
        "use" => "exchange_rate.record",
        "as" => "eur_usd_rate",
        "input" => %{
          "rate_date" => "2026-06-10",
          "from_currency" => "EUR",
          "to_currency" => "USD",
          "rate" => "1.10",
          "rate_type" => "spot",
          "source" => "ledger-ci-corpus",
          "source_reference" => "eur-usd-2026-06-10",
          "observed_at" => "2026-06-10T12:00:00Z"
        }
      },
      %{
        "use" => "period.close",
        "as" => "closed_period",
        "input" => %{"through" => "2026-05-31"}
      },
      %{
        "use" => "journal_entry.expect_closed_period",
        "as" => "closed_period_rejection",
        "input" => %{
          "source_id" => "ledger-ci-closed-period-probe",
          "entry_number" => "LEDGER-CI-CLOSED-001",
          "entry_date" => "2026-05-30",
          "debit_slot" => "cash",
          "credit_slot" => "revenue",
          "amount" => "25.00"
        }
      },
      invoice_step("ledger-ci-reversal", "100.00", "2026-06-01T12:00:00Z"),
      jobs_drain_step(),
      invoice_step("ledger-ci-reversal", "120.00", "2026-06-02T12:00:00Z"),
      invoice_step("ledger-ci-fx", "80.00", "2026-06-10T12:00:00Z", "EUR"),
      invoice_step("ledger-ci-tombstone", "75.00", "2026-06-12T12:00:00Z"),
      jobs_drain_step(),
      %{
        "use" => "document.tombstone",
        "as" => "tombstoned_invoice",
        "input" => %{
          "document_id" => "${invoice_ledger_ci_tombstone_75_00.document_id}",
          "document_type" => "${invoice_ledger_ci_tombstone_75_00.document_type}",
          "reason" => "Deterministic LedgerCI tombstone fixture"
        }
      },
      partial_payment_step(),
      expected_quarantine_step()
    ] ++ pair_steps(pair_count) ++ [jobs_drain_step()]
  end

  defp pair_steps(pair_count) do
    Enum.flat_map(1..pair_count, fn index ->
      suffix = index |> Integer.to_string() |> String.pad_leading(4, "0")
      day = index |> rem(20) |> Kernel.+(3) |> Integer.to_string() |> String.pad_leading(2, "0")

      steps = [
        invoice_step(
          "ledger-ci-invoice-#{suffix}",
          "#{100 + index}.25",
          "2026-06-#{day}T12:00:00Z"
        ),
        %{
          "use" => "expense.record",
          "as" => "dimensioned_expense_#{suffix}",
          "input" => %{
            "expense_id" => "ledger-ci-expense-#{suffix}",
            "connection_id" => "${primary_connection.id}",
            "currency" => "USD",
            "amount" => "#{20 + index}.50",
            "expense_date" => "2026-06-#{day}",
            "vendor_name" => "LedgerCI Vendor #{suffix}",
            "category" => "Software",
            "description" => "Deterministic dimensioned expense #{suffix}",
            "status" => "approved",
            "dimensions" => %{"department" => "engineering", "corpus_index" => suffix},
            "line_items" => [
              %{
                "amount" => "#{20 + index}.50",
                "description" => "Corpus software #{suffix}",
                "dimensions" => %{"project" => "ledger-ci", "region" => "west"}
              }
            ]
          }
        }
      ]

      if index == 1 do
        correction =
          steps
          |> List.last()
          |> put_in(["as"], "dimensioned_expense_#{suffix}_correction")
          |> put_in(["input", "amount"], "#{25 + index}.75")
          |> put_in(["input", "description"], "Corrected dimensioned expense #{suffix}")
          |> put_in(["input", "line_items", Access.at(0), "amount"], "#{25 + index}.75")

        steps ++ [correction]
      else
        steps
      end
    end)
  end

  defp invoice_step(source_id, amount, issued_at, currency \\ "USD") do
    %{
      "use" => "invoice.issue",
      "as" =>
        "invoice_#{String.replace(source_id, "-", "_")}_#{String.replace(amount, ".", "_")}",
      "input" => %{
        "invoice_id" => source_id,
        "connection_id" => "${primary_connection.id}",
        "currency" => currency,
        "total_amount" => amount,
        "issued_at" => issued_at,
        "dimensions" => %{"department" => "services", "source" => "ledger-ci-corpus"},
        "lines" => [
          %{
            "amount" => amount,
            "description" => "Deterministic LedgerCI services",
            "dimensions" => %{"project" => "ledger-ci"}
          }
        ]
      }
    }
  end

  defp partial_payment_step do
    %{
      "use" => "payment.record",
      "as" => "partial_payment",
      "input" => %{
        "payment_id" => "ledger-ci-partial-payment",
        "connection_id" => "${primary_connection.id}",
        "invoice_id" => "ledger-ci-reversal",
        "customer_id" => "ledger-ci-customer",
        "amount" => "40.00",
        "currency" => "USD",
        "status" => "completed",
        "payment_method" => "bank_transfer",
        "occurred_at" => "2026-06-15T12:00:00Z",
        "dimensions" => %{"settlement" => "partial"},
        "allocations" => [
          %{
            "allocation_id" => "ledger-ci-partial-allocation",
            "invoice_id" => "ledger-ci-reversal",
            "amount" => "40.00",
            "final_allocation" => false
          }
        ]
      }
    }
  end

  defp expected_quarantine_step do
    %{
      "use" => "invoice.issue",
      "as" => "expected_quarantine",
      "expect" => "quarantine",
      "input" => %{
        "invoice_id" => "ledger-ci-invalid-invoice",
        "connection_id" => "${primary_connection.id}",
        "currency" => "USD",
        "total_amount" => "10.00",
        "lines" => [
          %{
            "amount" => "10.00",
            "description" => "Intentionally dateless quarantine fixture"
          }
        ]
      }
    }
  end

  defp jobs_drain_step do
    %{"use" => "jobs.drain", "input" => %{"queue" => "policy_dispatch"}}
  end

  defp normalize_size!(size) when size in @sizes, do: size

  defp normalize_size!(size) when is_binary(size) do
    case Enum.find(@sizes, &(Atom.to_string(&1) == size)) do
      nil -> raise ArgumentError, "unknown LedgerCI corpus size: #{inspect(size)}"
      normalized -> normalized
    end
  end

  defp normalize_size!(size) do
    raise ArgumentError, "unknown LedgerCI corpus size: #{inspect(size)}"
  end
end
