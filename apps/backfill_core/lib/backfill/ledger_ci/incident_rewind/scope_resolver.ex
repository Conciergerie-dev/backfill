# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.IncidentRewind.ScopeResolver do
  @moduledoc """
  Resolves one immutable Incident Rewind scope from an explicit ledger snapshot.

  The selector is authoritative only when both the mutation-group UUID and its
  server-derived origin digest match. The selected group must be a committed
  connector group, and every selected occurrence must pass its persisted digest
  checks before it can enter the exclusion set.

  A later effective occurrence linked to excluded mutation ancestry is excluded
  only when its extension group and mutation lineage authenticate completely.
  Otherwise the scope records `causal_authentication_failed` so reconstruction
  reports the ambiguous dependency as a conflict instead of replaying it as an
  independent edit.

  This module is deliberately read-only and database-independent. Its caller is
  responsible for supplying groups, mutations, versions, and document guards
  from one consistent snapshot. The returned scope binds every replay input to
  `scope_digest`; later live orchestration must persist that value rather than
  resolving the scope again against moving production heads.
  """

  alias Backfill.LedgerCI.CanonicalJSON

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    DocumentTypeTransition,
    Replayability
  }

  @scope_version 1
  @effective_outcomes [:version_created, "version_created"]
  @non_effective_outcomes [:no_op, "no_op", :quarantined, "quarantined", :rejected, "rejected"]

  @type error :: %{
          required(:code) => atom(),
          required(:message) => String.t(),
          optional(:reason) => String.t()
        }

  @doc "Returns the active immutable-scope digest version."
  @spec version() :: pos_integer()
  def version, do: @scope_version

  @doc "Resolves an exact connector group and its causally bounded document histories."
  @spec resolve(map(), map()) :: {:ok, map()} | {:error, error()}
  def resolve(snapshot, selector) when is_map(snapshot) and is_map(selector) do
    with {:ok, tenant_id} <- required(snapshot, :tenant_id),
         {:ok, groups} <- required_list(snapshot, :groups),
         {:ok, mutations} <- required_list(snapshot, :mutations),
         {:ok, versions} <- required_list(snapshot, :versions),
         {:ok, guards} <- required_list(snapshot, :document_guards),
         :ok <- validate_tenant_rows(tenant_id, groups ++ mutations ++ versions ++ guards),
         {:ok, groups_by_id} <- index_unique(groups, :id, :duplicate_group_id),
         {:ok, mutations_by_id} <- index_unique(mutations, :id, :duplicate_mutation_id),
         {:ok, versions_by_id} <- index_unique(versions, :id, :duplicate_version_id),
         {:ok, guards_by_document} <-
           index_unique(guards, :document_id, :duplicate_document_guard),
         {:ok, selected_group_id} <- required(selector, :group_id),
         {:ok, selected_origin_digest} <- required(selector, :origin_digest),
         {:ok, selected_group} <- fetch_selected_group(groups_by_id, selected_group_id),
         :ok <- validate_selected_group(selected_group, selected_origin_digest),
         selected_mutations <-
           Enum.filter(mutations, &(get(&1, :mutation_group_id) == selected_group_id)),
         :ok <-
           validate_selected_mutations(selected_mutations, selected_group, versions_by_id),
         {:ok, excluded_ids} <-
           excluded_mutation_ids(
             selected_group,
             selected_mutations,
             mutations,
             mutations_by_id,
             groups_by_id,
             versions_by_id
           ) do
      scoped_occurrences =
        Enum.filter(mutations, fn mutation ->
          get(mutation, :mutation_group_id) == selected_group_id or
            MapSet.member?(excluded_ids, get(mutation, :id)) or
            (get(mutation, :outcome) in @effective_outcomes and
               Enum.any?(
                 [get(mutation, :causation_mutation_id), get(mutation, :root_mutation_id)],
                 &MapSet.member?(excluded_ids, &1)
               ))
        end)

      scoped_occurrence_ids = MapSet.new(scoped_occurrences, &get(&1, :id))

      scoped_document_ids =
        scoped_occurrences
        |> Enum.map(&get(&1, :document_id))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Enum.sort()

      scoped_document_id_set = MapSet.new(scoped_document_ids)
      mutations_by_document = Enum.group_by(mutations, &get(&1, :document_id))
      versions_by_document = Enum.group_by(versions, &get(&1, :document_id))

      documents =
        Enum.map(scoped_document_ids, fn document_id ->
          build_document_scope(
            document_id,
            excluded_ids,
            scoped_occurrence_ids,
            Map.get(mutations_by_document, document_id, []),
            Map.get(versions_by_document, document_id, []),
            versions_by_id,
            groups_by_id,
            guards_by_document
          )
        end)

      selected_group_snapshot = group_snapshot(selected_group)

      body = %{
        "codec" => "incident-rewind-scope-v#{@scope_version}",
        "tenant_id" => tenant_id,
        "selected_group" => selected_group_snapshot,
        "excluded_mutation_ids" => excluded_ids |> MapSet.to_list() |> Enum.sort(),
        "documents" => documents,
        "selected_occurrence_count" => length(selected_mutations),
        "excluded_occurrence_count" => MapSet.size(excluded_ids),
        "unaffected_head_count" =>
          Enum.count(versions, fn version ->
            get(version, :latest) == true and
              not MapSet.member?(scoped_document_id_set, get(version, :document_id))
          end)
      }

      {:ok,
       body
       |> Map.put("scope_digest_codec_version", @scope_version)
       |> Map.put("scope_digest", CanonicalJSON.sha256(body))}
    end
  rescue
    error ->
      {:error,
       %{
         code: :invalid_snapshot,
         message: "#{inspect(error.__struct__)}: #{Exception.message(error)}"
       }}
  end

  # The ordered fail-closed matrix keeps each rejected selection reason explicit.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_selected_group(group, selected_origin_digest) do
    cond do
      get(group, :group_kind) not in [:connector, "connector"] ->
        error(:selected_group_not_connector, "selected mutation group is not a connector group")

      get(group, :status) not in [:committed, "committed"] ->
        error(:selected_group_not_committed, "selected connector group is not committed")

      get(group, :origin_digest_codec_version) != Digest.group_version() ->
        error(
          :selected_group_digest_codec_unsupported,
          "selected connector group uses an unsupported origin digest codec"
        )

      get(group, :request_digest_codec_version) != Digest.group_version() ->
        error(
          :selected_group_request_digest_codec_unsupported,
          "selected connector group uses an unsupported request digest codec"
        )

      Digest.group_request(group) != get(group, :request_digest) ->
        error(
          :selected_group_request_digest_invalid,
          "selected connector group request digest is invalid"
        )

      get(group, :origin_digest) != selected_origin_digest ->
        error(:selected_group_digest_mismatch, "selected connector group digest does not match")

      Digest.group_origin(group) != selected_origin_digest ->
        error(:selected_group_digest_invalid, "selected connector group digest is invalid")

      get(group, :connector_connection_id) in [nil, ""] ->
        error(
          :selected_group_connection_missing,
          "selected connector group has no authoritative connection identity"
        )

      get(group, :connector_key) in [nil, ""] ->
        error(
          :selected_group_connector_missing,
          "selected connector group has no authoritative connector identity"
        )

      get(group, :extension_version_id) in [nil, ""] or
          get(group, :extension_digest) in [nil, ""] ->
        error(
          :selected_group_extension_missing,
          "selected connector group has no immutable extension identity"
        )

      get(group, :import_job_id) in [nil, ""] and get(group, :ingress_event_id) in [nil, ""] ->
        error(
          :selected_group_operation_missing,
          "selected connector group has no sync/import operation identity"
        )

      is_nil(get(group, :finalized_at)) ->
        error(
          :selected_group_finalization_missing,
          "selected connector group has no finalization timestamp"
        )

      true ->
        :ok
    end
  end

  defp validate_selected_mutations([], _group, _versions_by_id) do
    error(:selected_group_empty, "selected connector group contains no mutation occurrences")
  end

  defp validate_selected_mutations(mutations, group, versions_by_id) do
    ordinals = mutations |> Enum.map(&get(&1, :group_ordinal)) |> Enum.sort()

    cond do
      ordinals != Enum.to_list(1..length(ordinals)) ->
        error(
          :selected_group_ordinal_gap,
          "selected connector group does not have one contiguous occurrence sequence"
        )

      Enum.any?(
        mutations,
        &(get(&1, :outcome) not in (@effective_outcomes ++ @non_effective_outcomes))
      ) ->
        error(:selected_group_outcome_invalid, "selected connector group has an invalid outcome")

      true ->
        validate_selected_mutation_rows(mutations, group, versions_by_id)
    end
  end

  defp validate_selected_mutation_rows(mutations, group, versions_by_id) do
    Enum.reduce_while(mutations, :ok, fn mutation, :ok ->
      case validate_mutation_integrity(mutation, group) ||
             validate_version_links(mutation, versions_by_id) do
        nil ->
          {:cont, :ok}

        reason ->
          {:halt,
           error(
             :selected_mutation_invalid,
             "selected mutation #{get(mutation, :id)} failed immutable integrity validation",
             reason
           )}
      end
    end)
  end

  defp excluded_mutation_ids(
         selected_group,
         selected_mutations,
         mutations,
         mutations_by_id,
         groups_by_id,
         versions_by_id
       ) do
    seeds =
      selected_mutations
      |> Enum.filter(&(get(&1, :outcome) in @effective_outcomes))
      |> Enum.map(&get(&1, :id))
      |> MapSet.new()

    if MapSet.size(seeds) == 0 do
      error(
        :selected_group_has_no_effective_mutations,
        "selected connector group contains no committed effective mutations"
      )
    else
      {:ok,
       causal_closure(
         seeds,
         selected_group,
         mutations,
         mutations_by_id,
         groups_by_id,
         versions_by_id
       )}
    end
  end

  defp causal_closure(
         excluded_ids,
         selected_group,
         mutations,
         mutations_by_id,
         groups_by_id,
         versions_by_id
       ) do
    expanded =
      Enum.reduce(mutations, excluded_ids, fn mutation, acc ->
        parent_id = get(mutation, :causation_mutation_id)
        parent = Map.get(mutations_by_id, parent_id)
        root = Map.get(mutations_by_id, get(mutation, :root_mutation_id))
        group = Map.get(groups_by_id, get(mutation, :mutation_group_id))

        if deterministic_causal_child?(
             mutation,
             parent,
             root,
             group,
             selected_group,
             acc,
             versions_by_id
           ) do
          MapSet.put(acc, get(mutation, :id))
        else
          acc
        end
      end)

    if MapSet.equal?(expanded, excluded_ids) do
      expanded
    else
      causal_closure(
        expanded,
        selected_group,
        mutations,
        mutations_by_id,
        groups_by_id,
        versions_by_id
      )
    end
  end

  defp deterministic_causal_child?(
         _mutation,
         nil,
         _root,
         _group,
         _selected_group,
         _excluded_ids,
         _versions_by_id
       ),
       do: false

  defp deterministic_causal_child?(
         _mutation,
         _parent,
         nil,
         _group,
         _selected_group,
         _excluded_ids,
         _versions_by_id
       ),
       do: false

  defp deterministic_causal_child?(
         _mutation,
         _parent,
         _root,
         nil,
         _selected_group,
         _excluded_ids,
         _versions_by_id
       ),
       do: false

  defp deterministic_causal_child?(
         mutation,
         parent,
         root,
         group,
         selected_group,
         excluded_ids,
         versions_by_id
       ) do
    Enum.all?([
      MapSet.member?(excluded_ids, get(parent, :id)),
      get(mutation, :outcome) in @effective_outcomes,
      get(group, :status) in [:committed, "committed"],
      get(group, :group_kind) in [:extension, "extension"],
      get(group, :parent_group_id) == get(parent, :mutation_group_id),
      root_group_id(group) == root_group_id(selected_group),
      MapSet.member?(excluded_ids, get(root, :id)),
      get(root, :mutation_group_id) == get(selected_group, :id),
      is_nil(validate_group_integrity(group)),
      is_nil(validate_mutation_integrity(mutation, group)),
      is_nil(validate_version_links(mutation, versions_by_id))
    ])
  end

  # Snapshot assembly is explicit so every replay input is bound into the digest.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp build_document_scope(
         document_id,
         excluded_ids,
         scoped_occurrence_ids,
         document_mutations,
         document_versions,
         versions_by_id,
         groups_by_id,
         guards_by_document
       ) do
    document_mutations =
      Enum.sort_by(document_mutations, &{get(&1, :document_sequence) || 0, get(&1, :id)})

    first_scoped_index =
      Enum.find_index(document_mutations, fn mutation ->
        MapSet.member?(scoped_occurrence_ids, get(mutation, :id))
      end)

    occurrences =
      document_mutations
      |> Enum.drop(first_scoped_index || length(document_mutations))
      |> Enum.map(fn mutation ->
        group = Map.get(groups_by_id, get(mutation, :mutation_group_id))
        excluded? = MapSet.member?(excluded_ids, get(mutation, :id))

        %{
          "id" => get(mutation, :id),
          "mutation_group_id" => get(mutation, :mutation_group_id),
          "group_origin_digest" => group && get(group, :origin_digest),
          "group_kind" => group && normalize_atom(get(group, :group_kind)),
          "group_status" => group && normalize_atom(get(group, :status)),
          "group_ordinal" => get(mutation, :group_ordinal),
          "document_type" => get(mutation, :document_type),
          "document_sequence" => get(mutation, :document_sequence),
          "operation" => normalize_atom(get(mutation, :operation)),
          "outcome" => normalize_atom(get(mutation, :outcome)),
          "reason_code" => get(mutation, :reason_code),
          "causation_mutation_id" => get(mutation, :causation_mutation_id),
          "root_mutation_id" => get(mutation, :root_mutation_id),
          "expected_base_version_id" => get(mutation, :expected_base_version_id),
          "expected_base_content_hash" => get(mutation, :expected_base_content_hash),
          "result_version_id" => get(mutation, :result_version_id),
          "result_content_hash" => get(mutation, :result_content_hash),
          "target_locator" => get(mutation, :target_locator),
          "command_codec_version" => get(mutation, :command_codec_version),
          "command" => get(mutation, :command),
          "read_set" => get(mutation, :read_set),
          "write_set" => get(mutation, :write_set),
          "replayability" => normalize_atom(get(mutation, :replayability)),
          "replayability_reason" => get(mutation, :replayability_reason),
          "mutation_digest" => get(mutation, :mutation_digest),
          "mutation_digest_codec_version" => get(mutation, :mutation_digest_codec_version),
          "excluded" => excluded?,
          "causal_authentication_error" =>
            causal_authentication_error(mutation, excluded?, excluded_ids),
          "integrity_error" => occurrence_integrity_error(mutation, group, versions_by_id),
          "original_base" =>
            version_snapshot(Map.get(versions_by_id, get(mutation, :expected_base_version_id))),
          "intended_result" =>
            version_snapshot(Map.get(versions_by_id, get(mutation, :result_version_id)))
        }
      end)

    clean_base_id =
      occurrences
      |> Enum.find(& &1["excluded"])
      |> case do
        nil -> occurrences |> List.first() |> then(&(&1 && &1["expected_base_version_id"]))
        occurrence -> occurrence["expected_base_version_id"]
      end

    heads =
      document_versions
      |> Enum.filter(&(get(&1, :latest) == true))
      |> Enum.sort_by(&{get(&1, :version_sequence) || 0, get(&1, :id)})

    %{
      "document_type" => occurrences |> List.first() |> then(&(&1 && &1["document_type"])),
      "document_id" => document_id,
      "clean_base" => version_snapshot(Map.get(versions_by_id, clean_base_id)),
      "current_head" => heads |> List.first() |> version_snapshot(),
      "head_count" => length(heads),
      "guard" => guard_snapshot(Map.get(guards_by_document, document_id)),
      "occurrences" => occurrences
    }
  end

  defp causal_authentication_error(mutation, false, excluded_ids) do
    causal_ids = [get(mutation, :causation_mutation_id), get(mutation, :root_mutation_id)]

    if get(mutation, :outcome) in @effective_outcomes and
         Enum.any?(causal_ids, &MapSet.member?(excluded_ids, &1)) do
      "causal_authentication_failed"
    end
  end

  defp causal_authentication_error(_mutation, _excluded?, _excluded_ids), do: nil

  defp occurrence_integrity_error(_mutation, nil, _versions_by_id),
    do: "mutation_group_missing"

  defp occurrence_integrity_error(mutation, group, versions_by_id) do
    validate_group_integrity(group) ||
      validate_mutation_integrity(mutation, group) ||
      validate_version_links(mutation, versions_by_id)
  end

  defp validate_group_integrity(group) do
    cond do
      get(group, :request_digest_codec_version) != Digest.group_version() ->
        "group_request_digest_codec_unsupported"

      get(group, :origin_digest_codec_version) != Digest.group_version() ->
        "group_origin_digest_codec_unsupported"

      Digest.group_request(group) != get(group, :request_digest) ->
        "group_request_digest_invalid"

      Digest.group_origin(group) != get(group, :origin_digest) ->
        "group_origin_digest_invalid"

      get(group, :status) not in [:committed, "committed"] ->
        "group_not_committed"

      is_nil(get(group, :finalized_at)) ->
        "group_finalization_missing"

      true ->
        nil
    end
  end

  # Each persisted digest and codec declaration is an independent fail-closed gate.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_mutation_integrity(mutation, group) do
    component_version = get(mutation, :component_digest_codec_version)
    intent_version = get(mutation, :intent_digest_codec_version)
    mutation_version = get(mutation, :mutation_digest_codec_version)
    target_locator = get(mutation, :target_locator)

    cond do
      get(mutation, :mutation_group_id) != get(group, :id) ->
        "mutation_group_mismatch"

      component_version != Digest.set_version() ->
        "component_digest_codec_unsupported"

      intent_version not in [1, Digest.mutation_version()] ->
        "intent_digest_codec_unsupported"

      mutation_version not in [1, Digest.mutation_version()] ->
        "mutation_digest_codec_unsupported"

      is_nil(get(mutation, :document_id)) ->
        "mutation_document_id_missing"

      get(mutation, :document_type) == "finance.expense" and
          (not is_map(target_locator) or is_nil(get(mutation, :target_locator_digest))) ->
        "expense_target_locator_missing"

      not is_integer(get(mutation, :group_ordinal)) or get(mutation, :group_ordinal) < 1 ->
        "mutation_group_ordinal_invalid"

      not is_integer(get(mutation, :document_sequence)) or
          get(mutation, :document_sequence) < 1 ->
        "mutation_document_sequence_invalid"

      Digest.component(
        "command",
        get(mutation, :command),
        Digest.max_component_bytes(),
        component_version
      ) !=
          get(mutation, :command_digest) ->
        "command_digest_invalid"

      Digest.component(
        "read-set",
        get(mutation, :read_set),
        Digest.max_component_bytes(),
        component_version
      ) !=
          get(mutation, :read_set_digest) ->
        "read_set_digest_invalid"

      Digest.component(
        "write-set",
        get(mutation, :write_set),
        Digest.max_component_bytes(),
        component_version
      ) !=
          get(mutation, :write_set_digest) ->
        "write_set_digest_invalid"

      not is_nil(target_locator) and
          Digest.component("target-locator", target_locator, 8_192, component_version) !=
            get(mutation, :target_locator_digest) ->
        "target_locator_digest_invalid"

      Digest.mutation_intent(mutation, intent_version) != get(mutation, :intent_digest) ->
        "mutation_intent_digest_invalid"

      Digest.mutation(mutation, mutation_version) != get(mutation, :mutation_digest) ->
        "mutation_digest_invalid"

      Replayability.validate(
        get(mutation, :command_codec_version),
        get(mutation, :command),
        normalize_existing_atom(get(mutation, :replayability)),
        get(mutation, :replayability_reason)
      ) != :ok ->
        "replayability_declaration_invalid"

      true ->
        nil
    end
  rescue
    error ->
      "mutation_integrity_error:#{inspect(error.__struct__)}: #{Exception.message(error)}"
  end

  # Reciprocal version coverage is intentionally checked as an ordered validation matrix.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp validate_version_links(mutation, versions_by_id) do
    base = Map.get(versions_by_id, get(mutation, :expected_base_version_id))
    result = Map.get(versions_by_id, get(mutation, :result_version_id))

    cond do
      not is_nil(get(mutation, :expected_base_version_id)) and is_nil(base) ->
        "expected_base_version_missing"

      not is_nil(base) and
          version_content_hash(base) != get(mutation, :expected_base_content_hash) ->
        "expected_base_content_hash_invalid"

      not is_nil(base) and
          (get(base, :document_id) != get(mutation, :document_id) or
             (get(base, :document_type) != get(mutation, :document_type) and
                not DocumentTypeTransition.authenticates_version_types?(
                  mutation,
                  base,
                  result
                ))) ->
        "expected_base_document_link_invalid"

      get(mutation, :outcome) in @effective_outcomes and is_nil(result) ->
        "result_version_missing"

      get(mutation, :outcome) in @non_effective_outcomes and not is_nil(result) ->
        "non_effective_mutation_has_result_version"

      not is_nil(result) and version_content_hash(result) != get(mutation, :result_content_hash) ->
        "result_content_hash_invalid"

      not is_nil(result) and
          (get(result, :document_id) != get(mutation, :document_id) or
             get(result, :document_type) != get(mutation, :document_type)) ->
        "result_version_document_link_invalid"

      not is_nil(result) and get(result, :mutation_id) != get(mutation, :id) ->
        "result_version_mutation_link_invalid"

      not is_nil(result) and
          get(result, :parent_version_id) != get(mutation, :expected_base_version_id) ->
        "result_version_parent_link_invalid"

      not is_nil(result) and
          get(result, :provenance_coverage_state) not in [:covered, "covered"] ->
        "result_version_not_provenance_covered"

      not is_nil(result) and not is_nil(get(result, :provenance_coverage_reason)) ->
        "result_version_coverage_reason_invalid"

      not is_nil(result) and
          get(result, :canonical_content_hash_version) != CanonicalContent.version() ->
        "result_version_content_codec_unsupported"

      not is_nil(result) and
          (not is_integer(get(result, :version_sequence)) or get(result, :version_sequence) < 1) ->
        "result_version_sequence_invalid"

      not is_nil(result) and not is_nil(base) and
          get(result, :version_sequence) != get(base, :version_sequence) + 1 ->
        "result_version_sequence_gap"

      true ->
        nil
    end
  end

  defp fetch_selected_group(groups_by_id, group_id) do
    case Map.fetch(groups_by_id, group_id) do
      {:ok, group} -> {:ok, group}
      :error -> error(:selected_group_not_found, "selected connector group was not found")
    end
  end

  defp validate_tenant_rows(tenant_id, rows) do
    if Enum.all?(rows, &(get(&1, :tenant_id) == tenant_id)) do
      :ok
    else
      error(:cross_tenant_snapshot, "incident scope snapshot contains a row from another tenant")
    end
  end

  defp index_unique(rows, field, error_code) do
    Enum.reduce_while(rows, {:ok, %{}}, fn row, {:ok, index} ->
      key = get(row, field)

      cond do
        is_nil(key) -> {:halt, error(error_code, "incident scope row is missing #{field}")}
        Map.has_key?(index, key) -> {:halt, error(error_code, "duplicate #{field} in snapshot")}
        true -> {:cont, {:ok, Map.put(index, key, row)}}
      end
    end)
  end

  defp group_snapshot(group) do
    %{
      "id" => get(group, :id),
      "origin_digest" => get(group, :origin_digest),
      "origin_digest_codec_version" => get(group, :origin_digest_codec_version),
      "request_digest" => get(group, :request_digest),
      "request_digest_codec_version" => get(group, :request_digest_codec_version),
      "group_kind" => normalize_atom(get(group, :group_kind)),
      "status" => normalize_atom(get(group, :status)),
      "connector_key" => get(group, :connector_key),
      "connector_connection_id" => get(group, :connector_connection_id),
      "canonical_connection_id" => get(group, :canonical_connection_id),
      "extension_version_id" => get(group, :extension_version_id),
      "extension_digest" => get(group, :extension_digest),
      "import_job_id" => get(group, :import_job_id),
      "sync_run_id" => get(group, :sync_run_id),
      "stream" => get(group, :stream),
      "provider_event_id" => get(group, :provider_event_id),
      "accepted_at" => get(group, :accepted_at),
      "finalized_at" => get(group, :finalized_at)
    }
  end

  defp version_snapshot(nil), do: nil

  defp version_snapshot(version) do
    %{
      "id" => get(version, :id),
      "document_id" => get(version, :document_id),
      "document_type" => get(version, :document_type),
      "version_sequence" => get(version, :version_sequence),
      "parent_version_id" => get(version, :parent_version_id),
      "mutation_id" => get(version, :mutation_id),
      "canonical_content_hash" => version_content_hash(version),
      "canonical_content_hash_version" => get(version, :canonical_content_hash_version),
      "provenance_coverage_state" => normalize_atom(get(version, :provenance_coverage_state)),
      "provenance_coverage_reason" => get(version, :provenance_coverage_reason),
      "payload" => get(version, :payload),
      "latest" => get(version, :latest)
    }
  end

  defp guard_snapshot(nil), do: nil

  defp guard_snapshot(guard) do
    %{
      "document_id" => get(guard, :document_id),
      "period_status" => normalize_atom(get(guard, :period_status)),
      "payment_or_application_ids" => get(guard, :payment_or_application_ids) || [],
      "tombstone_or_delete" => get(guard, :tombstone_or_delete) || false,
      "coverage_complete" => get(guard, :coverage_complete) == true
    }
  end

  defp root_group_id(group), do: get(group, :root_group_id) || get(group, :id)

  defp version_content_hash(version) do
    computed = CanonicalContent.hash(get(version, :document_type), get(version, :payload))

    case get(version, :canonical_content_hash) do
      nil ->
        computed

      ^computed ->
        computed

      _other ->
        raise ArgumentError,
              "canonical version #{get(version, :id)} content hash does not match its payload"
    end
  end

  defp required(map, field) do
    case get(map, field) do
      value when value not in [nil, ""] -> {:ok, value}
      _other -> error(:missing_snapshot_field, "incident scope requires #{field}")
    end
  end

  defp required_list(map, field) do
    case get(map, field) do
      value when is_list(value) -> {:ok, value}
      _other -> error(:missing_snapshot_field, "incident scope requires list #{field}")
    end
  end

  defp get(value, key) when is_map(value) do
    case Map.fetch(value, key) do
      {:ok, result} -> result
      :error -> Map.get(value, Atom.to_string(key))
    end
  end

  defp normalize_atom(nil), do: nil
  defp normalize_atom(value) when is_atom(value), do: Atom.to_string(value)
  defp normalize_atom(value), do: value

  defp normalize_existing_atom(value) when is_binary(value), do: String.to_existing_atom(value)
  defp normalize_existing_atom(value), do: value

  defp error(code, message), do: {:error, %{code: code, message: message}}
  defp error(code, message, reason), do: {:error, %{code: code, message: message, reason: reason}}
end
