# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.Comparator do
  @moduledoc """
  Pure semantic comparison for two `LedgerState` values.

  Exact semantic-line multisets are cancelled before change pairing. A change
  is reported only when one remaining line on each side has the same unique,
  stable source-line key. Missing or ambiguous identity remains an explicit
  add/remove pair instead of being guessed into a change.
  """

  alias Backfill.Ledger.Reports.CashFlowStatement
  alias Backfill.LedgerCI.{CanonicalJSON, LedgerState, SemanticHash}

  @type result :: %{
          financial: map(),
          outcomes: map()
        }

  @doc "Compares financial meaning and lifecycle/outcome meaning independently."
  @spec compare(LedgerState.t(), LedgerState.t()) :: result()
  def compare(%LedgerState{} = base, %LedgerState{} = candidate) do
    validate_single_functional_currency!(base, candidate)

    base_financial_hash = LedgerState.financial_semantic_hash(base)
    candidate_financial_hash = LedgerState.financial_semantic_hash(candidate)
    base_outcome_hash = LedgerState.outcome_hash(base)
    candidate_outcome_hash = LedgerState.outcome_hash(candidate)

    {removed, added} =
      cancel_exact(
        flatten_lines(base.financial_entries),
        flatten_lines(candidate.financial_entries)
      )

    {changed, removed, added} = pair_unique_changes(removed, added)
    account_roll_forwards = roll_forwards(base, candidate, :account)
    period_roll_forwards = roll_forwards(base, candidate, :period)
    affected_documents = affected_documents(removed, added, changed)

    %{
      financial: %{
        base_hash: base_financial_hash,
        candidate_hash: candidate_financial_hash,
        equal?: base_financial_hash == candidate_financial_hash,
        lines_added: sort_canonical(added),
        lines_removed: sort_canonical(removed),
        lines_changed: sort_canonical(changed),
        account_roll_forwards: account_roll_forwards,
        period_roll_forwards: period_roll_forwards,
        statement_deltas: statement_deltas(base, candidate),
        closed_period_effects:
          closed_period_effects(removed, added, changed, candidate.period_lock),
        quarantine_delta: quarantine_delta(base.quarantines, candidate.quarantines),
        posting_coverage_delta:
          posting_coverage_delta(base.policy_outcomes, candidate.policy_outcomes),
        affected_documents: affected_documents,
        summary: summary(added, removed, changed, account_roll_forwards, affected_documents)
      },
      outcomes: %{
        base_hash: base_outcome_hash,
        candidate_hash: candidate_outcome_hash,
        equal?: base_outcome_hash == candidate_outcome_hash
      }
    }
  end

  defp flatten_lines(entries) do
    entries
    |> SemanticHash.canonicalize()
    |> Enum.flat_map(fn entry ->
      entry_context = Map.delete(entry, "lines")

      Enum.map(entry["lines"], fn line ->
        %{"entry" => entry_context, "line" => line}
      end)
    end)
  end

  defp roll_forwards(base, candidate, grouping) do
    base_balances = balances(base.financial_entries, grouping)
    candidate_balances = balances(candidate.financial_entries, grouping)

    base_balances
    |> Map.keys()
    |> Kernel.++(Map.keys(candidate_balances))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn key ->
      base_balance = Map.get(base_balances, key, Decimal.new(0))
      candidate_balance = Map.get(candidate_balances, key, Decimal.new(0))
      delta = Decimal.sub(candidate_balance, base_balance)

      if Decimal.equal?(delta, 0) do
        []
      else
        [
          roll_forward_record(
            grouping,
            key,
            base_balance,
            candidate_balance,
            delta
          )
        ]
      end
    end)
  end

  defp balances(entries, grouping) do
    entries
    |> flatten_lines()
    |> Enum.reduce(%{}, fn %{"entry" => entry, "line" => line}, balances ->
      key =
        case grouping do
          :account -> line["account_id"]
          :period -> {entry["posting_period"], line["account_id"]}
        end

      amount = functional_amount!(entry, line)

      signed = if line["direction"] == "debit", do: amount, else: Decimal.negate(amount)
      Map.update(balances, key, signed, &Decimal.add(&1, signed))
    end)
  end

  defp roll_forward_record(:account, account_id, base, candidate, delta) do
    %{
      "account_id" => account_id,
      "base_balance" => decimal_string(base),
      "candidate_balance" => decimal_string(candidate),
      "delta" => decimal_string(delta)
    }
  end

  defp roll_forward_record(:period, {period, account_id}, base, candidate, delta) do
    %{
      "posting_period" => period,
      "account_id" => account_id,
      "base_balance" => decimal_string(base),
      "candidate_balance" => decimal_string(candidate),
      "delta" => decimal_string(delta)
    }
  end

  defp affected_documents(removed, added, changed) do
    changed_lines = Enum.flat_map(changed, &[&1["before"], &1["after"]])

    (removed ++ added ++ changed_lines)
    |> Enum.map(&get_in(&1, ["entry", "lineage"]))
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq_by(&CanonicalJSON.encode!/1)
    |> sort_canonical()
  end

  defp closed_period_effects(removed, added, changed, period_lock) do
    closed_through = optional_date!(get(period_lock, :books_closed_through), "period-lock date")

    if is_nil(closed_through) do
      []
    else
      changed_lines = Enum.flat_map(changed, &[&1["before"], &1["after"]])

      (removed ++ added ++ changed_lines)
      |> Enum.filter(fn line ->
        effective_date =
          required_date!(get_in(line, ["entry", "effective_date"]), "effective date")

        Date.compare(effective_date, closed_through) in [:lt, :eq]
      end)
      |> Enum.map(fn line ->
        %{
          "effective_date" => get_in(line, ["entry", "effective_date"]),
          "posting_period" => get_in(line, ["entry", "posting_period"]),
          "lineage" => get_in(line, ["entry", "lineage"]),
          "account_id" => get_in(line, ["line", "account_id"])
        }
      end)
      |> Enum.uniq_by(&CanonicalJSON.encode!/1)
      |> sort_canonical()
    end
  end

  defp quarantine_delta(base, candidate) when is_list(base) and is_list(candidate) do
    base = Enum.map(base, &stable_quarantine/1)
    candidate = Enum.map(candidate, &stable_quarantine/1)
    {removed, added} = cancel_exact(base, candidate)

    %{
      "base_count" => length(base),
      "candidate_count" => length(candidate),
      "delta" => length(candidate) - length(base),
      "added" => sort_canonical(added),
      "removed" => sort_canonical(removed)
    }
  end

  defp quarantine_delta(_base, _candidate),
    do: raise(ArgumentError, "comparator quarantine snapshots must be lists")

  defp posting_coverage_delta(base, candidate) do
    base = stable_outcomes(base)
    candidate = stable_outcomes(candidate)

    %{
      "lost" => base -- candidate,
      "added" => candidate -- base,
      "base_count" => length(base),
      "candidate_count" => length(candidate)
    }
  end

  defp statement_deltas(base, candidate) do
    %{
      "balance_sheet" => statement_delta(base, candidate, :balance_sheet),
      "income_statement" => statement_delta(base, candidate, :income_statement),
      "cash_flow" => statement_delta(base, candidate, :cash_flow)
    }
  end

  defp statement_delta(base, candidate, statement) do
    base_totals = statement_totals(base, statement)
    candidate_totals = statement_totals(candidate, statement)

    base_totals
    |> Map.keys()
    |> Kernel.++(Map.keys(candidate_totals))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.flat_map(fn classification ->
      base_amount = Map.get(base_totals, classification, Decimal.new(0))
      candidate_amount = Map.get(candidate_totals, classification, Decimal.new(0))
      delta = Decimal.sub(candidate_amount, base_amount)

      if Decimal.equal?(delta, 0) do
        []
      else
        [
          %{
            "classification" => classification,
            "base_amount" => decimal_string(base_amount),
            "candidate_amount" => decimal_string(candidate_amount),
            "delta" => decimal_string(delta)
          }
        ]
      end
    end)
  end

  defp statement_totals(state, :cash_flow), do: cash_flow_totals(state)

  defp statement_totals(state, statement) do
    descriptors = account_descriptors(state.accounts)

    state.financial_entries
    |> balances(:account)
    |> Enum.reduce(%{}, fn {account_id, debit_balance}, totals ->
      add_statement_total(totals, statement, descriptors, account_id, debit_balance)
    end)
  end

  defp cash_flow_totals(state) do
    descriptors = account_descriptors(state.accounts)

    state.financial_entries
    |> balances(:account)
    |> Enum.reduce(%{}, &add_cash_flow_total(&1, &2, descriptors))
  end

  defp add_cash_flow_total({account_id, debit_balance}, totals, descriptors) do
    descriptor = account_descriptor!(descriptors, account_id)
    type = descriptor |> get(:type) |> normalize_string() |> require_account_type!(account_id)
    classification = cash_flow_classification(descriptor)

    cond do
      type in ["revenue", "income", "expense"] ->
        add_cash_flow_net_income(totals, descriptor, classification, debit_balance)

      type in ["asset", "liability", "equity"] ->
        add_cash_flow_balance_sheet(totals, classification, debit_balance)

      true ->
        totals
    end
  end

  defp add_cash_flow_net_income(totals, descriptor, classification, debit_balance) do
    if classification == "non_cash_addback" and get(descriptor, :cash_flow_override?) do
      totals
    else
      amount = Decimal.negate(debit_balance)
      Map.update(totals, "operating", amount, &Decimal.add(&1, amount))
    end
  end

  defp add_cash_flow_balance_sheet(totals, classification, debit_balance) do
    case cash_flow_section(classification) do
      nil ->
        totals

      section ->
        amount = Decimal.negate(debit_balance)
        Map.update(totals, section, amount, &Decimal.add(&1, amount))
    end
  end

  defp add_statement_total(totals, statement, descriptors, account_id, debit_balance) do
    descriptor = account_descriptor!(descriptors, account_id)
    type = descriptor |> get(:type) |> normalize_string() |> require_account_type!(account_id)

    case statement_classification(statement, type, descriptor) do
      nil ->
        totals

      classification ->
        natural_balance = natural_balance(type, debit_balance)
        Map.update(totals, classification, natural_balance, &Decimal.add(&1, natural_balance))
    end
  end

  defp natural_balance(type, debit_balance)
       when type in ["liability", "equity", "revenue", "income"],
       do: Decimal.negate(debit_balance)

  defp natural_balance(_type, debit_balance), do: debit_balance

  defp account_descriptors(accounts) when is_map(accounts), do: accounts

  defp account_descriptors(accounts) when is_list(accounts) do
    Map.new(accounts, &{get(&1, :account_id) || get(&1, :id), &1})
  end

  defp account_descriptor!(descriptors, account_id) do
    case Map.fetch(descriptors, account_id) do
      {:ok, descriptor} when is_map(descriptor) ->
        descriptor

      _missing ->
        raise ArgumentError, "missing account descriptor for account_id #{inspect(account_id)}"
    end
  end

  defp require_account_type!(nil, account_id),
    do: raise(ArgumentError, "missing account type for account_id #{inspect(account_id)}")

  defp require_account_type!(type, _account_id), do: type

  defp statement_classification(:balance_sheet, type, descriptor)
       when type in ["asset", "liability", "equity"] do
    get(descriptor, :sub_type) || type
  end

  defp statement_classification(:income_statement, type, descriptor)
       when type in ["revenue", "income", "expense"] do
    get(descriptor, :sub_type) || type
  end

  defp statement_classification(_statement, _type, _descriptor), do: nil

  defp cash_flow_classification(descriptor) do
    classification =
      get(descriptor, :cash_flow_classification) ||
        get(descriptor, :cash_flow_category) ||
        CashFlowStatement.classify_account(descriptor)

    normalize_string(classification)
  end

  defp cash_flow_section(classification)
       when classification in ["operating", "investing", "financing"],
       do: classification

  defp cash_flow_section("non_cash_addback"), do: "operating"
  defp cash_flow_section(_classification), do: nil

  defp stable_outcomes(outcomes) do
    outcomes
    |> Enum.map(fn outcome ->
      %{
        "document_id" => get(outcome, :document_id),
        "document_version_id" => get(outcome, :document_version_id),
        "policy_id" => get(outcome, :policy_id),
        "outcome" => get(outcome, :outcome)
      }
    end)
    |> Enum.uniq_by(&CanonicalJSON.encode!/1)
    |> sort_canonical()
  end

  defp summary(added, removed, changed, roll_forwards, affected_documents) do
    "#{length(affected_documents)} document(s), #{length(added)} line(s) added, " <>
      "#{length(removed)} removed, #{length(changed)} changed across " <>
      "#{length(roll_forwards)} account(s)"
  end

  defp validate_single_functional_currency!(base, candidate) do
    entries = base.financial_entries ++ candidate.financial_entries

    currencies =
      entries
      |> Enum.flat_map(fn entry ->
        entry_currency =
          normalize_currency(get(entry, :functional_currency)) ||
            raise ArgumentError,
                  "comparator requires functional currency on every financial entry"

        case get(entry, :lines) do
          lines when is_list(lines) ->
            [
              entry_currency
              | Enum.map(lines, fn line ->
                  normalize_currency(get(line, :functional_currency)) || entry_currency
                end)
            ]

          _missing ->
            raise ArgumentError, "comparator requires loaded financial entry lines"
        end
      end)
      |> Enum.uniq()

    if length(currencies) > 1 do
      raise ArgumentError,
            "comparator single-currency mode received multiple functional currencies: #{inspect(Enum.sort(currencies))}"
    end

    :ok
  end

  defp stable_quarantine(quarantine) when is_map(quarantine) do
    %{
      "tenant_id" => get(quarantine, :tenant_id),
      "workflow" => get(quarantine, :workflow),
      "reason" => get(quarantine, :reason),
      "payload_hash" => get(quarantine, :payload_hash),
      "status" => get(quarantine, :status),
      "occurrence_count" => get(quarantine, :occurrence_count),
      "details" => get(quarantine, :details),
      "import_job_id" => get(quarantine, :import_job_id)
    }
  end

  defp stable_quarantine(_quarantine),
    do: raise(ArgumentError, "comparator quarantine entries must be maps")

  defp cancel_exact(base, candidate) do
    base_groups = Enum.group_by(base, &CanonicalJSON.encode!/1)
    candidate_groups = Enum.group_by(candidate, &CanonicalJSON.encode!/1)

    base_groups
    |> Map.keys()
    |> Kernel.++(Map.keys(candidate_groups))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce({[], []}, fn encoded, {removed, added} ->
      base_values = Map.get(base_groups, encoded, [])
      candidate_values = Map.get(candidate_groups, encoded, [])
      cancelled = min(length(base_values), length(candidate_values))

      {
        Enum.drop(base_values, cancelled) ++ removed,
        Enum.drop(candidate_values, cancelled) ++ added
      }
    end)
  end

  defp pair_unique_changes(removed, added) do
    removed_by_key = group_by_stable_key(removed)
    added_by_key = group_by_stable_key(added)

    keys =
      removed_by_key
      |> Map.keys()
      |> Kernel.++(Map.keys(added_by_key))
      |> Enum.uniq()
      |> Enum.sort()

    {changed, paired_removed, paired_added} =
      Enum.reduce(keys, {[], MapSet.new(), MapSet.new()}, fn key,
                                                             {changes, removed_ids, added_ids} ->
        case {Map.get(removed_by_key, key, []), Map.get(added_by_key, key, [])} do
          {[{removed_id, before}], [{added_id, candidate_line}]} ->
            change = %{
              "stable_key" => stable_key(before),
              "before" => before,
              "after" => candidate_line
            }

            {
              [change | changes],
              MapSet.put(removed_ids, removed_id),
              MapSet.put(added_ids, added_id)
            }

          _ambiguous_or_one_sided ->
            {changes, removed_ids, added_ids}
        end
      end)

    remaining_removed = reject_indexes(removed, paired_removed)
    remaining_added = reject_indexes(added, paired_added)

    {changed, remaining_removed, remaining_added}
  end

  defp group_by_stable_key(lines) do
    lines
    |> Enum.with_index()
    |> Enum.reduce(%{}, fn {line, index}, groups ->
      case stable_key(line) do
        nil ->
          groups

        key ->
          Map.update(groups, CanonicalJSON.encode!(key), [{index, line}], &[{index, line} | &1])
      end
    end)
  end

  defp stable_key(%{"entry" => entry, "line" => line}) do
    case line["source_line_id"] do
      source_line_id when is_binary(source_line_id) and source_line_id != "" ->
        lineage = entry["lineage"]

        %{
          "document_id" => lineage["document_id"],
          "document_version_id" => lineage["document_version_id"],
          "policy_id" => lineage["policy_id"],
          "role" => reversal_role(entry["reversal_of"]),
          "source_line_id" => source_line_id
        }

      _missing ->
        nil
    end
  end

  defp reversal_role(nil), do: "primary"
  defp reversal_role(lineage), do: %{"reversal_of" => lineage}

  defp reject_indexes(values, indexes) do
    values
    |> Enum.with_index()
    |> Enum.reject(fn {_value, index} -> MapSet.member?(indexes, index) end)
    |> Enum.map(&elem(&1, 0))
  end

  defp sort_canonical(values), do: Enum.sort_by(values, &CanonicalJSON.encode!/1)

  defp decimal_string(decimal), do: decimal |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp functional_amount!(entry, line) do
    functional_amount =
      case line["direction"] do
        "debit" -> line["functional_debit_amount"]
        "credit" -> line["functional_credit_amount"]
      end

    if functional_amount do
      decimal!(functional_amount)
    else
      functional_currency = line["functional_currency"] || entry["functional_currency"]

      transaction_currency =
        line["transaction_currency"] || entry["primary_transaction_currency"]

      if functional_currency && functional_currency == transaction_currency do
        decimal!(line["amount"])
      else
        raise ArgumentError,
              "comparator requires a functional amount when transaction and functional currencies differ"
      end
    end
  end

  defp decimal!(value) do
    {:ok, decimal} = Decimal.cast(value)
    decimal
  end

  defp optional_date!(nil, _label), do: nil
  defp optional_date!(value, label), do: required_date!(value, label)

  defp required_date!(nil, label), do: raise(ArgumentError, "comparator requires #{label}")
  defp required_date!(%Date{} = value, _label), do: value

  defp required_date!(value, label) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _reason} -> raise ArgumentError, "comparator received malformed #{label}"
    end
  end

  defp required_date!(_value, label),
    do: raise(ArgumentError, "comparator received malformed #{label}")

  defp get(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, value} -> value
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp normalize_string(value) when is_atom(value), do: Atom.to_string(value)
  defp normalize_string(value), do: value

  defp normalize_currency(nil), do: nil
  defp normalize_currency(value), do: value |> to_string() |> String.upcase()
end
