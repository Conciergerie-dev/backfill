# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.Invariants do
  @moduledoc """
  Pure, fail-closed LedgerCI invariant evaluation.

  Callers supply an already-loaded ledger snapshot. This module performs no
  queries and owns the blocking policy for every invariant; a caller cannot
  downgrade a failed accounting invariant by adding flags to the input.
  """

  alias Backfill.LedgerCI.CanonicalJSON

  @invariant_order [
    :functional_currency_balance,
    :transaction_currency_balance,
    :accounting_equation,
    :lifecycle_lineage,
    :policy_coverage,
    :closed_periods,
    :quarantine,
    :determinism
  ]
  @blocking MapSet.new(@invariant_order)
  @inactive_run_statuses MapSet.new(~w(reversed superseded failed pending_reversal))
  @active_primary_entry_statuses MapSet.new(~w(draft posted))
  @active_reversal_entry_statuses MapSet.new(~w(draft posted pending_reversal))

  @type result :: %{
          name: atom(),
          status: :passed | :failed,
          blocking: boolean(),
          details: map()
        }

  @doc "Evaluates the blocking ledger invariants in stable order."
  @spec evaluate(map()) :: [result()]
  def evaluate(input) when is_map(input) do
    entries = fetch!(input, :entries)
    policy_runs = fetch!(input, :policy_runs)

    unless is_list(entries) and is_list(policy_runs) do
      raise ArgumentError, "entries and policy_runs must be lists"
    end

    checks = %{
      functional_currency_balance: balance_details(entries, :functional),
      transaction_currency_balance: balance_details(entries, :transaction),
      accounting_equation:
        accounting_equation_details(fetch!(input, :accounting_equation_control_points)),
      lifecycle_lineage:
        lifecycle_details(entries, policy_runs, get(input, :empty_policy_run_ids) || []),
      policy_coverage:
        coverage_details(
          fetch!(input, :expected_policy_coverage),
          fetch!(input, :candidate_policy_coverage)
        ),
      closed_periods: closed_period_details(fetch!(input, :closed_period_effects)),
      quarantine:
        quarantine_details(
          fetch!(input, :base_quarantine),
          fetch!(input, :candidate_quarantine)
        ),
      determinism:
        determinism_details(
          fetch!(input, :first_semantic_hash),
          fetch!(input, :second_semantic_hash)
        )
    }

    Enum.map(@invariant_order, fn name ->
      details = Map.fetch!(checks, name)

      %{
        name: name,
        status: if(details.issues == [], do: :passed, else: :failed),
        blocking: MapSet.member?(@blocking, name),
        details: Map.delete(details, :issues) |> Map.put(:issues, details.issues)
      }
    end)
  end

  def evaluate(_input), do: raise(ArgumentError, "invariant input must be a map")

  defp balance_details(entries, basis) do
    issues =
      entries
      |> Enum.with_index()
      |> Enum.flat_map(fn {entry, index} -> entry_balance_issues(entry, index, basis) end)
      |> stable_sort()

    %{checked_entries: length(entries), issues: issues}
  end

  defp entry_balance_issues(entry, index, basis) do
    case get(entry, :lines) do
      lines when is_list(lines) and lines != [] ->
        entry
        |> balance_lines(lines, basis)
        |> case do
          {:ok, totals} ->
            unbalanced_totals(totals, entry, index, basis)

          {:error, line_issues} ->
            Enum.map(line_issues, &Map.put(&1, :entry, entry_ref(entry, index)))
        end

      _missing ->
        [%{code: :missing_lines, entry: entry_ref(entry, index), basis: basis}]
    end
  end

  defp balance_lines(entry, lines, basis) do
    lines
    |> Enum.with_index()
    |> Enum.reduce({%{}, []}, fn {line, line_index}, {totals, issues} ->
      case valued_line(entry, line, basis) do
        {:ok, currency, debit, credit} ->
          {add_currency_totals(totals, currency, debit, credit), issues}

        {:error, code} ->
          {totals, [%{code: code, line_index: line_index, basis: basis} | issues]}
      end
    end)
    |> case do
      {totals, []} -> {:ok, totals}
      {_totals, issues} -> {:error, Enum.reverse(issues)}
    end
  end

  defp add_currency_totals(totals, currency, debit, credit) do
    Map.update(totals, currency, {debit, credit}, fn {debits, credits} ->
      {Decimal.add(debits, debit), Decimal.add(credits, credit)}
    end)
  end

  defp valued_line(entry, line, basis) do
    {currency_key, entry_currency_key, debit_key, credit_key} =
      case basis do
        :functional ->
          {:functional_currency, :functional_currency, :functional_debit_amount,
           :functional_credit_amount}

        :transaction ->
          {:transaction_currency, :primary_transaction_currency, :transaction_debit_amount,
           :transaction_credit_amount}
      end

    currency = get(line, currency_key) || get(entry, entry_currency_key)

    with true <- is_binary(currency) and String.trim(currency) != "",
         {:ok, debit} <- decimal_or_zero(get(line, debit_key)),
         {:ok, credit} <- decimal_or_zero(get(line, credit_key)),
         true <- not (is_nil(get(line, debit_key)) and is_nil(get(line, credit_key))),
         true <- Decimal.compare(debit, 0) != :lt and Decimal.compare(credit, 0) != :lt,
         true <- Decimal.equal?(debit, 0) or Decimal.equal?(credit, 0) do
      {:ok, String.upcase(currency), debit, credit}
    else
      false -> {:error, :invalid_currency_amounts}
      {:error, _reason} -> {:error, :invalid_currency_amounts}
    end
  end

  defp unbalanced_totals(totals, entry, index, basis) do
    totals
    |> Enum.flat_map(fn {currency, {debits, credits}} ->
      if Decimal.equal?(debits, credits) do
        []
      else
        [
          %{
            code: :unbalanced_entry,
            entry: entry_ref(entry, index),
            basis: basis,
            currency: currency,
            debits: decimal_string(debits),
            credits: decimal_string(credits)
          }
        ]
      end
    end)
  end

  defp accounting_equation_details([]) do
    %{
      checked_control_points: 0,
      control_points: [],
      issues: [%{code: :missing_accounting_equation_control_points}]
    }
  end

  defp accounting_equation_details(control_points) when is_list(control_points) do
    {normalized, issues} =
      control_points
      |> Enum.with_index()
      |> Enum.reduce({[], []}, fn {control_point, index}, {normalized, issues} ->
        case accounting_equation_control_point(control_point, index) do
          {:ok, point, []} -> {[point | normalized], issues}
          {:ok, point, point_issues} -> {[point | normalized], point_issues ++ issues}
          {:error, issue} -> {normalized, [issue | issues]}
        end
      end)

    %{
      checked_control_points: length(control_points),
      control_points: stable_sort(normalized),
      issues: stable_sort(issues)
    }
  end

  defp accounting_equation_details(_control_points) do
    %{
      checked_control_points: 0,
      control_points: [],
      issues: [%{code: :invalid_accounting_equation_control_points}]
    }
  end

  defp accounting_equation_control_point(control_point, index) when is_map(control_point) do
    name = get(control_point, :name) || get(control_point, :control_point)
    currency = get(control_point, :currency)

    with true <- is_binary(to_string_or_nil(name)) and String.trim(to_string(name)) != "",
         true <- is_binary(currency) and String.trim(currency) != "",
         {:ok, assets} <- required_decimal(get(control_point, :assets)),
         {:ok, liabilities} <- required_decimal(get(control_point, :liabilities)),
         {:ok, equity} <- required_decimal(get(control_point, :equity)) do
      difference = assets |> Decimal.sub(liabilities) |> Decimal.sub(equity)

      normalized = %{
        name: to_string(name),
        currency: String.upcase(currency),
        assets: decimal_string(assets),
        liabilities: decimal_string(liabilities),
        equity: decimal_string(equity),
        difference: decimal_string(difference)
      }

      issues =
        if Decimal.equal?(difference, 0) do
          []
        else
          [Map.put(normalized, :code, :accounting_equation_unbalanced)]
        end

      {:ok, normalized, issues}
    else
      _invalid -> {:error, %{code: :invalid_accounting_equation_control_point, index: index}}
    end
  end

  defp accounting_equation_control_point(_control_point, index),
    do: {:error, %{code: :invalid_accounting_equation_control_point, index: index}}

  defp lifecycle_details(entries, policy_runs, empty_policy_run_ids) do
    {runs_by_id, duplicate_run_ids} = index_by_id(policy_runs)
    {entries_by_id, duplicate_entry_ids} = index_by_id(entries)
    empty_policy_run_ids = MapSet.new(empty_policy_run_ids)

    issues =
      Enum.map(duplicate_run_ids, &%{code: :duplicate_policy_run_id, policy_run_id: &1}) ++
        Enum.map(duplicate_entry_ids, &%{code: :duplicate_journal_entry_id, entry_id: &1}) ++
        Enum.flat_map(entries, &entry_lineage_issues(&1, runs_by_id)) ++
        Enum.flat_map(
          policy_runs,
          &run_lifecycle_issues(&1, entries_by_id, empty_policy_run_ids)
        ) ++
        policy_version_identity_issues(policy_runs) ++
        duplicate_active_run_issues(policy_runs) ++
        duplicate_active_primary_entry_issues(entries) ++
        reversal_lineage_issues(entries, entries_by_id) ++
        duplicate_stable_lineage_issues(entries)

    %{
      checked_entries: length(entries),
      checked_policy_runs: length(policy_runs),
      issues: stable_sort(issues)
    }
  end

  defp entry_lineage_issues(entry, runs_by_id) do
    run_id = get(entry, :policy_run_id) || get(entry, :policy_id)
    lineage_kind = normalize_status(get(entry, :lineage_kind))

    cond do
      lineage_kind in [nil, "policy_run"] and not is_nil(run_id) ->
        policy_run_lineage_issues(entry, run_id, runs_by_id)

      lineage_kind in ["manual_workflow", "system_adjustment"] ->
        explicit_lineage_issues(entry, lineage_kind)

      lineage_kind == "legacy_unclassified" ->
        [%{code: :legacy_unclassified_lineage, entry_id: get(entry, :id)}]

      is_nil(lineage_kind) ->
        [%{code: :missing_policy_run_lineage, entry_id: get(entry, :id)}]

      true ->
        [
          %{
            code: :invalid_lineage_kind,
            entry_id: get(entry, :id),
            lineage_kind: lineage_kind
          }
        ]
    end
  end

  defp policy_run_lineage_issues(entry, run_id, runs_by_id) do
    entry_id = get(entry, :id)

    if Map.has_key?(runs_by_id, run_id) do
      run = Map.fetch!(runs_by_id, run_id)

      key_issues =
        if stable_lineage_key?(get(entry, :lineage_key)) or is_nil(get(entry, :lineage_kind)) do
          []
        else
          [%{code: :missing_stable_lineage_key, entry_id: entry_id, lineage_kind: :policy_run}]
        end

      (key_issues ++
         [
           lineage_mismatch(entry, run, :canonical_document_id),
           lineage_mismatch(entry, run, :canonical_document_version_id),
           run_entry_link_mismatch(entry, run)
         ])
      |> Enum.reject(&is_nil/1)
    else
      [%{code: :orphan_journal_entry, entry_id: entry_id, policy_run_id: run_id}]
    end
  end

  defp explicit_lineage_issues(entry, lineage_kind) do
    if stable_lineage_key?(get(entry, :lineage_key)) do
      []
    else
      [
        %{
          code: :missing_stable_lineage_key,
          entry_id: get(entry, :id),
          lineage_kind: lineage_kind
        }
      ]
    end
  end

  defp lineage_mismatch(entry, run, field) do
    entry_value = get(entry, field)
    run_value = get(run, field)

    if is_nil(entry_value) or is_nil(run_value) or entry_value != run_value do
      %{
        code: :lineage_mismatch,
        entry_id: get(entry, :id),
        policy_run_id: get(run, :id),
        field: field,
        entry_value: entry_value,
        run_value: run_value
      }
    end
  end

  defp run_entry_link_mismatch(entry, run) do
    entry_id = get(entry, :id)

    linked_ids =
      [get(run, :journal_entry_id), get(run, :reversal_entry_id)] |> Enum.reject(&is_nil/1)

    pending_reversal_draft? =
      normalize_status(get(run, :status)) == "pending_reversal" and
        normalize_status(get(entry, :status)) == "draft" and
        get(entry, :reverses_entry_id) == get(run, :journal_entry_id)

    if is_nil(entry_id) or (entry_id not in linked_ids and not pending_reversal_draft?) do
      %{
        code: :policy_run_entry_link_mismatch,
        entry_id: entry_id,
        policy_run_id: get(run, :id),
        linked_entry_ids: Enum.sort(linked_ids)
      }
    end
  end

  defp run_lifecycle_issues(run, entries_by_id, empty_policy_run_ids) do
    status = normalize_status(get(run, :status))
    run_id = get(run, :id)
    journal_entry_id = get(run, :journal_entry_id)
    reversal_entry_id = get(run, :reversal_entry_id)

    case status do
      status when status in ["pending", "running"] ->
        [%{code: :incomplete_policy_run, policy_run_id: run_id, status: status}]

      "completed" ->
        if MapSet.member?(empty_policy_run_ids, run_id) do
          []
        else
          required_entry_issues(run_id, :journal_entry_id, journal_entry_id, entries_by_id)
        end

      "pending_reversal" ->
        required_entry_issues(run_id, :journal_entry_id, journal_entry_id, entries_by_id)

      "reversed" ->
        required_entry_issues(run_id, :journal_entry_id, journal_entry_id, entries_by_id) ++
          required_entry_issues(run_id, :reversal_entry_id, reversal_entry_id, entries_by_id)

      status when status in ["failed", "superseded"] ->
        []

      _unknown ->
        [%{code: :invalid_policy_run_status, policy_run_id: run_id, status: status}]
    end
  end

  defp required_entry_issues(run_id, field, entry_id, entries_by_id) do
    if is_nil(entry_id) or not Map.has_key?(entries_by_id, entry_id) do
      [
        %{
          code: :missing_policy_run_entry,
          policy_run_id: run_id,
          field: field,
          entry_id: entry_id
        }
      ]
    else
      []
    end
  end

  defp policy_version_identity_issues(policy_runs) do
    Enum.flat_map(policy_runs, fn run ->
      tenant_id = get(run, :tenant_id)
      policy_id = get(run, :policy_id)
      document_id = get(run, :canonical_document_id)
      version_id = get(run, :canonical_document_version_id)

      if Enum.any?([tenant_id, policy_id, document_id, version_id], &is_nil/1) do
        [
          %{
            code: :missing_policy_run_version_identity,
            tenant_id: tenant_id,
            policy_id: policy_id,
            document_id: document_id,
            document_version_id: version_id,
            policy_run_id: get(run, :id)
          }
        ]
      else
        []
      end
    end)
  end

  defp duplicate_active_run_issues(policy_runs) do
    policy_runs
    |> Enum.reject(&MapSet.member?(@inactive_run_statuses, normalize_status(get(&1, :status))))
    |> Enum.group_by(&{get(&1, :tenant_id), get(&1, :canonical_document_id), get(&1, :policy_id)})
    |> Enum.flat_map(fn
      {{tenant_id, document_id, policy_id}, [_single]} ->
        if is_nil(tenant_id) or is_nil(document_id) or is_nil(policy_id) do
          [
            %{
              code: :missing_policy_run_identity,
              tenant_id: tenant_id,
              document_id: document_id,
              policy_id: policy_id
            }
          ]
        else
          []
        end

      {{tenant_id, document_id, policy_id}, runs} ->
        [
          %{
            code: :duplicate_active_policy_runs,
            tenant_id: tenant_id,
            document_id: document_id,
            policy_id: policy_id,
            policy_run_ids: runs |> Enum.map(&get(&1, :id)) |> Enum.sort()
          }
        ]
    end)
  end

  defp duplicate_active_primary_entry_issues(entries) do
    entries
    |> Enum.filter(fn entry ->
      MapSet.member?(@active_primary_entry_statuses, normalize_status(get(entry, :status))) and
        is_nil(get(entry, :reverses_entry_id))
    end)
    |> Enum.group_by(&{get(&1, :tenant_id), get(&1, :canonical_document_id), get(&1, :policy_id)})
    |> Enum.flat_map(fn
      {_key, [_single]} ->
        []

      {{tenant_id, document_id, policy_run_id}, duplicates} ->
        [
          %{
            code: :duplicate_active_primary_entries,
            tenant_id: tenant_id,
            document_id: document_id,
            policy_run_id: policy_run_id,
            entry_ids: duplicates |> Enum.map(&get(&1, :id)) |> Enum.sort()
          }
        ]
    end)
  end

  defp reversal_lineage_issues(entries, entries_by_id) do
    orphan_reversal_issues(entries, entries_by_id) ++ duplicate_active_reversal_issues(entries)
  end

  defp orphan_reversal_issues(entries, entries_by_id) do
    Enum.flat_map(entries, &reversal_reference_issues(&1, entries_by_id))
  end

  defp reversal_reference_issues(entry, entries_by_id) do
    entry_id = get(entry, :id)

    case get(entry, :reverses_entry_id) do
      nil ->
        []

      ^entry_id ->
        [%{code: :self_reversing_entry, entry_id: entry_id}]

      original_id ->
        orphan_reversal_reference_issues(entries_by_id, entry_id, original_id)
    end
  end

  defp orphan_reversal_reference_issues(entries_by_id, entry_id, original_id) do
    if Map.has_key?(entries_by_id, original_id) do
      []
    else
      [
        %{
          code: :orphan_reversal_entry,
          entry_id: entry_id,
          reverses_entry_id: original_id
        }
      ]
    end
  end

  defp duplicate_active_reversal_issues(entries) do
    entries
    |> Enum.filter(fn entry ->
      not is_nil(get(entry, :reverses_entry_id)) and
        MapSet.member?(@active_reversal_entry_statuses, normalize_status(get(entry, :status)))
    end)
    |> Enum.group_by(&get(&1, :reverses_entry_id))
    |> Enum.flat_map(fn
      {_original_id, [_single]} ->
        []

      {original_id, duplicates} ->
        [
          %{
            code: :duplicate_active_reversals,
            reverses_entry_id: original_id,
            entry_ids: duplicates |> Enum.map(&get(&1, :id)) |> Enum.sort()
          }
        ]
    end)
  end

  defp duplicate_stable_lineage_issues(entries) do
    entries
    |> Enum.filter(&stable_lineage_key?(get(&1, :lineage_key)))
    |> Enum.group_by(&{normalize_status(get(&1, :lineage_kind)), get(&1, :lineage_key)})
    |> Enum.flat_map(fn
      {_lineage, [_single]} ->
        []

      {{lineage_kind, lineage_key}, duplicates} ->
        [
          %{
            code: :duplicate_stable_lineage,
            lineage_kind: lineage_kind,
            lineage_key: lineage_key,
            entry_ids: duplicates |> Enum.map(&get(&1, :id)) |> Enum.sort()
          }
        ]
    end)
  end

  defp stable_lineage_key?(value),
    do: is_binary(value) and String.trim(value) != ""

  defp coverage_details(expected, candidate) when is_list(expected) and is_list(candidate) do
    {expected_keys, expected_issues} = coverage_snapshot(expected, :expected)
    {candidate_keys, candidate_issues} = coverage_snapshot(candidate, :candidate)

    lost =
      expected_keys
      |> MapSet.difference(candidate_keys)
      |> MapSet.to_list()
      |> Enum.sort()
      |> Enum.map(fn {tenant_id, document_id, document_version_id, policy_id} ->
        %{
          tenant_id: tenant_id,
          document_id: document_id,
          document_version_id: document_version_id,
          policy_id: policy_id
        }
      end)

    issues =
      expected_issues ++
        candidate_issues ++
        if(lost == [], do: [], else: [%{code: :lost_policy_coverage, lost: lost}])

    %{
      expected_count: MapSet.size(expected_keys),
      candidate_count: MapSet.size(candidate_keys),
      issues: issues
    }
  end

  defp coverage_details(_expected, _candidate) do
    raise ArgumentError, "policy coverage inputs must be lists"
  end

  defp coverage_snapshot(coverage, side) do
    coverage
    |> Enum.with_index()
    |> Enum.reduce({MapSet.new(), []}, fn {item, index}, {keys, issues} ->
      case coverage_key(item) do
        {:ok, key} ->
          {MapSet.put(keys, key), issues}

        {:error, identity} ->
          issue =
            Map.merge(identity, %{
              code: :invalid_policy_coverage_identity,
              side: side,
              index: index
            })

          {keys, [issue | issues]}
      end
    end)
    |> then(fn {keys, issues} -> {keys, stable_sort(issues)} end)
  end

  defp coverage_key(coverage) do
    tenant_id = get(coverage, :tenant_id)
    document_id = get(coverage, :document_id) || get(coverage, :canonical_document_id)

    document_version_id =
      get(coverage, :document_version_id) || get(coverage, :canonical_document_version_id)

    policy_id = get(coverage, :policy_id)

    identity = %{
      tenant_id: tenant_id,
      document_id: document_id,
      document_version_id: document_version_id,
      policy_id: policy_id
    }

    if Enum.any?(Map.values(identity), &is_nil/1) do
      {:error, identity}
    else
      {:ok, {tenant_id, document_id, document_version_id, policy_id}}
    end
  end

  defp closed_period_details(effects) when is_list(effects) do
    sorted = stable_sort(effects)
    issues = if sorted == [], do: [], else: [%{code: :closed_period_effects, effects: sorted}]
    %{effect_count: length(sorted), issues: issues}
  end

  defp closed_period_details(_effects),
    do: raise(ArgumentError, "closed period effects must be a list")

  defp quarantine_details(base, candidate) do
    with {:ok, base_snapshot} <- quarantine_snapshot(base),
         {:ok, candidate_snapshot} <- quarantine_snapshot(candidate) do
      new_items = new_quarantine_items(base_snapshot.items, candidate_snapshot.items)
      increased? = candidate_snapshot.count > base_snapshot.count

      issues =
        if increased? or new_items != [] do
          [
            %{
              code: :quarantine_increased,
              base_count: base_snapshot.count,
              candidate_count: candidate_snapshot.count,
              new_items: new_items
            }
          ]
        else
          []
        end

      %{
        base_count: base_snapshot.count,
        candidate_count: candidate_snapshot.count,
        issues: issues
      }
    else
      {:error, reason} -> %{base_count: nil, candidate_count: nil, issues: [%{code: reason}]}
    end
  end

  defp quarantine_snapshot(value) when is_integer(value) and value >= 0,
    do: {:ok, %{count: value, items: nil}}

  defp quarantine_snapshot(value) when is_list(value),
    do: {:ok, %{count: length(value), items: stable_sort(value)}}

  defp quarantine_snapshot(value) when is_map(value) do
    case get(value, :items) do
      items when is_list(items) ->
        quarantine_items_snapshot(items, get(value, :count) || get(value, :total))

      _no_items ->
        quarantine_count_snapshot(get(value, :count) || get(value, :total))
    end
  end

  defp quarantine_snapshot(_value), do: {:error, :invalid_quarantine_snapshot}

  defp quarantine_items_snapshot(items, nil),
    do: {:ok, %{count: length(items), items: stable_sort(items)}}

  defp quarantine_items_snapshot(items, count)
       when is_integer(count) and count >= length(items),
       do: {:ok, %{count: count, items: stable_sort(items)}}

  defp quarantine_items_snapshot(_items, _count), do: {:error, :invalid_quarantine_snapshot}

  defp quarantine_count_snapshot(count) when is_integer(count) and count >= 0,
    do: {:ok, %{count: count, items: nil}}

  defp quarantine_count_snapshot(_count), do: {:error, :invalid_quarantine_snapshot}

  defp new_quarantine_items(_base, nil), do: []
  defp new_quarantine_items(nil, candidate), do: candidate

  defp new_quarantine_items(base, candidate) do
    frequencies = Enum.frequencies_by(base, &CanonicalJSON.encode!/1)

    candidate
    |> Enum.reduce({frequencies, []}, fn item, {remaining, new_items} ->
      encoded = CanonicalJSON.encode!(item)

      case Map.get(remaining, encoded, 0) do
        count when count > 0 -> {Map.put(remaining, encoded, count - 1), new_items}
        _missing -> {remaining, [item | new_items]}
      end
    end)
    |> elem(1)
    |> Enum.reverse()
  end

  defp determinism_details(first, second) do
    issues =
      cond do
        not valid_hash?(first) or not valid_hash?(second) ->
          [%{code: :invalid_determinism_hash}]

        first != second ->
          [%{code: :determinism_mismatch, first_hash: first, second_hash: second}]

        true ->
          []
      end

    %{first_hash: first, second_hash: second, issues: issues}
  end

  defp index_by_id(records) do
    records
    |> Enum.reduce({%{}, []}, fn record, {indexed, duplicates} ->
      case get(record, :id) do
        nil -> {indexed, duplicates}
        id when is_map_key(indexed, id) -> {indexed, [id | duplicates]}
        id -> {Map.put(indexed, id, record), duplicates}
      end
    end)
    |> then(fn {indexed, duplicates} -> {indexed, duplicates |> Enum.uniq() |> Enum.sort()} end)
  end

  defp entry_ref(entry, index), do: get(entry, :id) || get(entry, :lineage) || index

  defp decimal_or_zero(nil), do: {:ok, Decimal.new(0)}
  defp decimal_or_zero(%Decimal{} = value), do: {:ok, value}
  defp decimal_or_zero(value) when is_integer(value), do: {:ok, Decimal.new(value)}
  defp decimal_or_zero(value) when is_float(value), do: {:ok, Decimal.from_float(value)}

  defp decimal_or_zero(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> {:ok, decimal}
      _invalid -> {:error, :invalid_decimal}
    end
  end

  defp decimal_or_zero(_value), do: {:error, :invalid_decimal}

  defp required_decimal(nil), do: {:error, :missing_decimal}
  defp required_decimal(value), do: decimal_or_zero(value)

  defp decimal_string(value), do: value |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp valid_hash?(value),
    do: is_binary(value) and Regex.match?(~r/\A[0-9a-f]{64}\z/, value)

  defp normalize_status(nil), do: nil
  defp normalize_status(value), do: value |> to_string() |> String.downcase()

  defp to_string_or_nil(nil), do: nil
  defp to_string_or_nil(value), do: to_string(value)

  defp stable_sort(values), do: Enum.sort_by(values, &CanonicalJSON.encode!/1)

  defp fetch!(map, key) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.fetch!(map, Atom.to_string(key))
    end
  end

  defp get(%_{} = struct, key), do: Map.get(struct, key)
  defp get(map, key) when is_map(map), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
  defp get(_value, _key), do: nil
end
