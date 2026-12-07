# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.IncidentRewind.ExpenseReconstructor do
  @moduledoc """
  Pure selective reconstruction for provenance-covered Expense histories.

  Excluded occurrences are skipped. Every later effective occurrence is
  three-way replayed from its authenticated original base and intended result:
  unchanged fields receive the intended value, already-intended values become
  no-ops, unwritten values remain untouched, and divergent overlapping writes
  become conflicts. Stable `line_key` identity is the only line authority.
  Because the v1 command contract carries no authoritative line position,
  replayed line additions append deterministically; list-order-sensitive content
  hashes may therefore differ from a source re-sync with another line order.

  Reconstruction leaves schema-derived fields such as header totals as replayed.
  Before a candidate can be applied, those values must be recomputed and
  validated against its merged lines through `ExpenseWorkflow`.

  The result assigns exactly one of `excluded`, `preserved`, `no_op`,
  `conflict`, or `unsupported` to every scoped occurrence. It performs no
  persistence and cannot apply a candidate to production.
  """

  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.Provenance.CanonicalContent
  alias Backfill.Provenance.Codecs.Expense

  @result_version 1
  @scope_version 1
  @document_type "finance.expense"
  @classifications ~w(excluded preserved no_op conflict unsupported)
  @effective_outcome "version_created"
  @non_effective_outcomes ~w(no_op quarantined rejected)
  @missing :__incident_rewind_missing__

  @doc "Returns the active reconstruction-result codec version."
  @spec version() :: pos_integer()
  def version, do: @result_version

  @doc "Returns a reconstruction result for every document in an immutable Incident Rewind scope."
  @spec reconstruct(map()) :: {:ok, map()} | {:error, map()}
  def reconstruct(scope) when is_map(scope) do
    with :ok <- validate_scope_digest(scope) do
      documents = Enum.map(scope["documents"], &reconstruct_document/1)
      classifications = Enum.flat_map(documents, & &1["classifications"])

      counts =
        Map.new(@classifications, fn classification ->
          {classification, Enum.count(classifications, &(&1["classification"] == classification))}
        end)

      body = %{
        "codec" => "incident-rewind-expense-reconstruction-v#{@result_version}",
        "tenant_id" => scope["tenant_id"],
        "scope_digest" => scope["scope_digest"],
        "selected_group" => scope["selected_group"],
        "classification_counts" => counts,
        "document_counts" => %{
          "reconstructed" => Enum.count(documents, &(&1["status"] == "reconstructed")),
          "conflict" => Enum.count(documents, &(&1["status"] == "conflict")),
          "unsupported" => Enum.count(documents, &(&1["status"] == "unsupported"))
        },
        "documents" => documents
      }

      {:ok, Map.put(body, "result_digest", CanonicalJSON.sha256(body))}
    end
  rescue
    error ->
      {:error,
       %{
         code: :invalid_scope,
         message: "#{inspect(error.__struct__)}: #{Exception.message(error)}"
       }}
  end

  defp validate_scope_digest(scope) do
    digest_body = Map.drop(scope, ["scope_digest", "scope_digest_codec_version"])

    cond do
      scope["scope_digest_codec_version"] != @scope_version ->
        error(:scope_digest_codec_unsupported, "incident scope digest codec is unsupported")

      scope["scope_digest"] != CanonicalJSON.sha256(digest_body) ->
        error(:scope_digest_invalid, "incident scope digest does not match its contents")

      not is_list(scope["documents"]) ->
        error(:scope_documents_invalid, "incident scope documents are invalid")

      true ->
        :ok
    end
  end

  defp reconstruct_document(document) do
    occurrences = document["occurrences"] || []
    preflight_reason = document_preflight_reason(document)
    initial_payload = get_in(document, ["clean_base", "payload"])

    state = %{
      payload: initial_payload,
      blocked: preflight_reason && {:unsupported, preflight_reason},
      original_head_id: get_in(document, ["clean_base", "id"]),
      classifications: []
    }

    reconstructed = Enum.reduce(occurrences, state, &replay_occurrence/2)
    classifications = Enum.reverse(reconstructed.classifications)

    status = document_status(reconstructed.blocked, classifications)

    candidate_payload = if(status == "reconstructed", do: reconstructed.payload)

    candidate_content_hash =
      candidate_payload && CanonicalContent.hash(@document_type, candidate_payload)

    current_head_content_hash = get_in(document, ["current_head", "canonical_content_hash"])

    %{
      "document_type" => document["document_type"],
      "document_id" => document["document_id"],
      "status" => status,
      "candidate_payload" => candidate_payload,
      "candidate_content_hash" => candidate_content_hash,
      "current_head_content_hash" => current_head_content_hash,
      "correction_required" =>
        status == "reconstructed" and candidate_content_hash != current_head_content_hash,
      "classifications" => classifications
    }
  end

  defp document_status({:unsupported, _reason}, _classifications), do: "unsupported"
  defp document_status({:conflict, _reason}, _classifications), do: "conflict"

  defp document_status(nil, classifications) do
    cond do
      Enum.any?(classifications, &(&1["classification"] == "unsupported")) -> "unsupported"
      Enum.any?(classifications, &(&1["classification"] == "conflict")) -> "conflict"
      true -> "reconstructed"
    end
  end

  # Each guard is an explicit v1 support boundary, not a recoverable validation warning.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp document_preflight_reason(document) do
    guard = document["guard"]
    occurrences = document["occurrences"] || []
    sequences = Enum.map(occurrences, & &1["document_sequence"])

    cond do
      document["document_type"] != @document_type ->
        "document_type_unsupported"

      document["head_count"] != 1 or is_nil(document["current_head"]) ->
        "current_head_not_unique"

      is_nil(guard) ->
        "document_guard_missing"

      guard["period_status"] != "open" ->
        "closed_period_unsupported"

      guard["payment_or_application_ids"] != [] ->
        "payment_or_application_unsupported"

      guard["tombstone_or_delete"] ->
        "tombstone_or_delete_unsupported"

      not guard["coverage_complete"] ->
        "mutation_coverage_incomplete"

      is_nil(document["clean_base"]) ->
        "document_created_by_excluded_occurrence"

      not clean_base_supported?(get_in(document, ["clean_base", "payload"])) ->
        "clean_base_replayability_unsupported"

      not contiguous_positive?(sequences) ->
        "document_sequence_gap"

      original_head_id(occurrences, get_in(document, ["clean_base", "id"])) !=
          get_in(document, ["current_head", "id"]) ->
        "current_head_lineage_mismatch"

      true ->
        nil
    end
  end

  defp clean_base_supported?(payload) when is_map(payload) do
    payload
    |> Expense.build!(payload)
    |> Expense.classify()
    |> case do
      {:replayable, nil} -> true
      _classification -> false
    end
  rescue
    _error -> false
  end

  defp clean_base_supported?(_payload), do: false

  defp replay_occurrence(occurrence, state) do
    cond do
      occurrence["excluded"] ->
        state
        |> advance_original_head(occurrence)
        |> classify(occurrence, "excluded", "selected_or_deterministic_causal_effect", [])

      occurrence["outcome"] in @non_effective_outcomes ->
        state
        |> classify(occurrence, "no_op", "original_#{occurrence["outcome"]}", [])

      not is_nil(state.blocked) ->
        {classification, reason} = state.blocked

        state
        |> advance_original_head(occurrence)
        |> classify(occurrence, Atom.to_string(classification), reason, [])

      occurrence["outcome"] != @effective_outcome ->
        state
        |> block(:unsupported, "mutation_outcome_unsupported")
        |> advance_original_head(occurrence)
        |> classify(occurrence, "unsupported", "mutation_outcome_unsupported", [])

      not is_nil(occurrence["integrity_error"]) ->
        reason = occurrence["integrity_error"]

        state
        |> block(:unsupported, reason)
        |> advance_original_head(occurrence)
        |> classify(occurrence, "unsupported", reason, [])

      not is_nil(occurrence["causal_authentication_error"]) ->
        reason = occurrence["causal_authentication_error"]

        state
        |> block(:conflict, reason)
        |> advance_original_head(occurrence)
        |> classify(occurrence, "conflict", reason, [])

      occurrence["expected_base_version_id"] != state.original_head_id ->
        state
        |> block(:conflict, "causal_sequence_base_mismatch")
        |> advance_original_head(occurrence)
        |> classify(occurrence, "conflict", "causal_sequence_base_mismatch", [])

      true ->
        replay_effective_occurrence(occurrence, state)
    end
  end

  defp replay_effective_occurrence(occurrence, state) do
    with :ok <- validate_replay_contract(occurrence),
         {:replayable, nil} <- Expense.classify(occurrence["command"]),
         {:ok, payload, changed_paths} <- merge_occurrence(state.payload, occurrence) do
      classification = if changed_paths == [], do: "no_op", else: "preserved"

      %{state | payload: payload}
      |> advance_original_head(occurrence)
      |> classify(
        occurrence,
        classification,
        if(classification == "no_op", do: "intended_result_already_present"),
        changed_paths
      )
    else
      {:conflict_required, reason} ->
        state
        |> block(:conflict, reason)
        |> advance_original_head(occurrence)
        |> classify(occurrence, "conflict", reason, [])

      {:unsupported, reason} ->
        state
        |> block(:unsupported, reason)
        |> advance_original_head(occurrence)
        |> classify(occurrence, "unsupported", reason, [])

      {:conflict, paths} ->
        state
        |> block(:conflict, "overlapping_write_conflict")
        |> advance_original_head(occurrence)
        |> classify(occurrence, "conflict", "overlapping_write_conflict", paths)

      {:error, reason} ->
        state
        |> block(:unsupported, reason)
        |> advance_original_head(occurrence)
        |> classify(occurrence, "unsupported", reason, [])
    end
  end

  # Command, read-set, write-set, and result reciprocity are separate codec gates.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_replay_contract(occurrence) do
    base = occurrence["original_base"]
    intended = occurrence["intended_result"]
    command = occurrence["command"]
    read_set = occurrence["read_set"]
    write_set = occurrence["write_set"]

    cond do
      occurrence["command_codec_version"] != Expense.version() ->
        {:unsupported, "expense_command_codec_unsupported"}

      not is_map(base) or not is_map(intended) ->
        {:unsupported, "expense_replay_versions_missing"}

      not is_map(command) or
          CanonicalContent.hash(@document_type, command["payload"] || %{}) !=
            intended["canonical_content_hash"] ->
        {:unsupported, "expense_command_result_mismatch"}

      not valid_read_set?(read_set, occurrence, base) ->
        {:unsupported, "expense_read_set_invalid"}

      Expense.write_set(command, base["payload"]) != write_set ->
        {:unsupported, "expense_write_set_invalid"}

      true ->
        :ok
    end
  end

  defp valid_read_set?(read_set, occurrence, base) when is_map(read_set) do
    Map.keys(read_set) |> Enum.sort() == ["document_head", "target_locator"] and
      read_set["target_locator"] == occurrence["target_locator"] and
      read_set["document_head"] == %{
        "document_id" => base["document_id"],
        "version_id" => base["id"],
        "version_sequence" => base["version_sequence"],
        "content_hash" => base["canonical_content_hash"]
      }
  end

  defp valid_read_set?(_read_set, _occurrence, _base), do: false

  defp merge_occurrence(reconstructed, occurrence) do
    base = get_in(occurrence, ["original_base", "payload"])
    intended = get_in(occurrence, ["intended_result", "payload"])
    write_set = occurrence["write_set"]

    with {:ok, after_headers, header_paths} <-
           merge_headers(reconstructed, base, intended, write_set["header"]),
         {:ok, after_lines, line_paths} <-
           merge_lines(after_headers, base, intended, write_set["lines"]) do
      {:ok, after_lines, Enum.sort(header_paths ++ line_paths)}
    end
  end

  defp merge_headers(reconstructed, base, intended, changes) when is_list(changes) do
    Enum.reduce_while(changes, {:ok, reconstructed, []}, fn change, {:ok, payload, paths} ->
      case merge_header_change(payload, base, intended, change) do
        {:ok, merged, true} -> {:cont, {:ok, merged, [change["path"] | paths]}}
        {:ok, merged, false} -> {:cont, {:ok, merged, paths}}
        {:conflict, _field} -> {:halt, {:conflict, [change["path"]]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp merge_headers(_reconstructed, _base, _intended, _changes),
    do: {:error, "expense_header_write_set_invalid"}

  defp merge_header_change(payload, base, intended, change) do
    with {:ok, field} <- header_field(change) do
      merge_value(
        payload,
        field,
        Map.get(base, field, @missing),
        Map.get(intended, field, @missing)
      )
    end
  end

  defp merge_lines(reconstructed, base, intended, changes) when is_list(changes) do
    base_lines = index_lines(base["lines"] || [])
    intended_lines = index_lines(intended["lines"] || [])

    Enum.reduce_while(changes, {:ok, reconstructed, []}, fn change, {:ok, payload, paths} ->
      case merge_line_change(payload, base_lines, intended_lines, change) do
        {:ok, merged, changed_paths} ->
          {:cont, {:ok, merged, changed_paths ++ paths}}

        {:conflict, conflict_paths} ->
          {:halt, {:conflict, conflict_paths}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  defp merge_lines(_reconstructed, _base, _intended, _changes),
    do: {:error, "expense_line_write_set_invalid"}

  defp merge_line_change(payload, _base_lines, intended_lines, %{
         "line_key" => line_key,
         "operation" => "add",
         "paths" => paths
       })
       when is_binary(line_key) and is_list(paths) do
    current_lines = index_lines(payload["lines"] || [])
    current = Map.get(current_lines, line_key, @missing)
    intended = Map.get(intended_lines, line_key, @missing)

    cond do
      intended == @missing ->
        {:error, "expense_added_line_missing_from_result"}

      current == @missing ->
        changed_paths =
          case Enum.map(paths, & &1["path"]) do
            [] -> ["/lines/#{escape_pointer(line_key)}"]
            written_paths -> written_paths
          end

        {:ok, append_line(payload, intended), changed_paths}

      current == intended ->
        {:ok, payload, []}

      true ->
        {:conflict, ["/lines/#{escape_pointer(line_key)}"]}
    end
  end

  defp merge_line_change(payload, base_lines, _intended_lines, %{
         "line_key" => line_key,
         "operation" => "remove",
         "paths" => []
       })
       when is_binary(line_key) do
    current = Map.get(index_lines(payload["lines"] || []), line_key, @missing)
    base = Map.get(base_lines, line_key, @missing)

    cond do
      base == @missing ->
        {:error, "expense_removed_line_missing_from_base"}

      current == base ->
        {:ok, remove_line(payload, line_key), ["/lines/#{escape_pointer(line_key)}"]}

      current == @missing ->
        {:ok, payload, []}

      true ->
        {:conflict, ["/lines/#{escape_pointer(line_key)}"]}
    end
  end

  defp merge_line_change(payload, base_lines, intended_lines, %{
         "line_key" => line_key,
         "operation" => "update",
         "paths" => paths
       })
       when is_binary(line_key) and is_list(paths) do
    current_lines = index_lines(payload["lines"] || [])
    current = Map.get(current_lines, line_key)
    base = Map.get(base_lines, line_key)
    intended = Map.get(intended_lines, line_key)

    if is_nil(current) or is_nil(base) or is_nil(intended) do
      {:conflict, ["/lines/#{escape_pointer(line_key)}"]}
    else
      merge_line_fields(paths, line_key, current, base, intended, [])
      |> case do
        {:ok, merged_line, changed_paths} ->
          {:ok, replace_line(payload, line_key, merged_line), changed_paths}

        other ->
          other
      end
    end
  end

  defp merge_line_change(_payload, _base_lines, _intended_lines, _change),
    do: {:error, "expense_line_write_set_invalid"}

  defp merge_line_fields([], _line_key, line, _base, _intended, changed_paths),
    do: {:ok, line, changed_paths}

  defp merge_line_fields([change | rest], line_key, line, base, intended, changed_paths) do
    with {:ok, field} <- line_field(change, line_key),
         {:ok, merged, changed?} <-
           merge_value(
             line,
             field,
             Map.get(base, field, @missing),
             Map.get(intended, field, @missing)
           ) do
      next_paths = if changed?, do: [change["path"] | changed_paths], else: changed_paths
      merge_line_fields(rest, line_key, merged, base, intended, next_paths)
    else
      {:conflict, _field} -> {:conflict, [change["path"]]}
      {:error, reason} -> {:error, reason}
    end
  end

  defp merge_value(container, field, base_value, intended_value) do
    current_value = Map.get(container, field, @missing)

    cond do
      current_value == base_value ->
        {:ok, put_or_delete(container, field, intended_value), current_value != intended_value}

      current_value == intended_value ->
        {:ok, container, false}

      true ->
        {:conflict, field}
    end
  end

  defp header_field(%{"path" => "/" <> encoded_field, "operation" => operation})
       when operation in ["set", "remove"] do
    if String.contains?(encoded_field, "/") or encoded_field == "lines" do
      {:error, "expense_header_write_path_invalid"}
    else
      {:ok, unescape_pointer(encoded_field)}
    end
  end

  defp header_field(_change), do: {:error, "expense_header_write_path_invalid"}

  defp line_field(%{"path" => path, "operation" => operation}, line_key)
       when operation in ["set", "remove"] do
    case String.split(path, "/") do
      ["", "lines", encoded_key, encoded_field]
      when encoded_key != "" and encoded_field != "" ->
        if unescape_pointer(encoded_key) == line_key do
          {:ok, unescape_pointer(encoded_field)}
        else
          {:error, "expense_line_write_path_key_mismatch"}
        end

      _other ->
        {:error, "expense_line_write_path_invalid"}
    end
  end

  defp line_field(_change, _line_key), do: {:error, "expense_line_write_path_invalid"}

  defp put_or_delete(container, field, @missing), do: Map.delete(container, field)
  defp put_or_delete(container, field, value), do: Map.put(container, field, value)

  defp index_lines(lines) do
    Map.new(lines, fn line -> {line["line_key"], line} end)
  end

  defp append_line(payload, line) do
    Map.update(payload, "lines", [line], &(&1 ++ [line]))
  end

  defp remove_line(payload, line_key) do
    Map.update(
      payload,
      "lines",
      [],
      &Enum.reject(&1, fn line -> line["line_key"] == line_key end)
    )
  end

  defp replace_line(payload, line_key, merged_line) do
    Map.update(payload, "lines", [], fn lines ->
      Enum.map(lines, &replace_line_value(&1, line_key, merged_line))
    end)
  end

  defp replace_line_value(%{"line_key" => line_key}, line_key, merged_line), do: merged_line
  defp replace_line_value(line, _line_key, _merged_line), do: line

  defp original_head_id(occurrences, clean_base_id) do
    Enum.reduce(occurrences, clean_base_id, fn occurrence, head_id ->
      if occurrence["outcome"] == @effective_outcome do
        occurrence["result_version_id"]
      else
        head_id
      end
    end)
  end

  defp contiguous_positive?([]), do: false

  defp contiguous_positive?(sequences) do
    Enum.all?(sequences, &(is_integer(&1) and &1 > 0)) and
      Enum.chunk_every(sequences, 2, 1, :discard)
      |> Enum.all?(fn [left, right] -> right == left + 1 end)
  end

  defp advance_original_head(state, occurrence) do
    if occurrence["outcome"] == @effective_outcome do
      %{state | original_head_id: occurrence["result_version_id"]}
    else
      state
    end
  end

  defp block(state, classification, reason), do: %{state | blocked: {classification, reason}}

  defp classify(state, occurrence, classification, reason, paths) do
    entry = %{
      "mutation_id" => occurrence["id"],
      "mutation_group_id" => occurrence["mutation_group_id"],
      "document_sequence" => occurrence["document_sequence"],
      "classification" => classification,
      "reason" => reason,
      "paths" => Enum.sort(paths)
    }

    %{state | classifications: [entry | state.classifications]}
  end

  defp escape_pointer(value) do
    value
    |> String.replace("~", "~0")
    |> String.replace("/", "~1")
  end

  defp unescape_pointer(value) do
    value
    |> String.replace("~1", "/")
    |> String.replace("~0", "~")
  end

  defp error(code, message), do: {:error, %{code: code, message: message}}
end
