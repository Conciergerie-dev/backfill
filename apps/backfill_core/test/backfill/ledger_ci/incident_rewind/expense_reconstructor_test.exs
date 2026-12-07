# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.IncidentRewind.ExpenseReconstructorTest do
  use ExUnit.Case, async: true

  alias Backfill.Documents.Hash
  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.LedgerCI.IncidentRewind.{ExpenseReconstructor, ScopeResolver}

  alias Backfill.Provenance.{
    CanonicalContent,
    Digest,
    DocumentTypeTransitionCodec,
    MutationEnvelope
  }

  alias Backfill.Provenance.Codecs.Expense

  @document_type "finance.expense"
  @accepted_at ~U[2026-07-20 12:00:00.000000Z]

  test "matches the authored Expense incident oracle" do
    %{snapshot: snapshot, selector: selector, expectations: expectations, corpus: corpus} =
      corpus_snapshot()

    assert {:ok, scope} = ScopeResolver.resolve(snapshot, selector)
    assert {:ok, result} = ExpenseReconstructor.reconstruct(scope)
    assert scope["unaffected_head_count"] == 1

    Enum.each(corpus["cases"], fn corpus_case ->
      expectation = Map.fetch!(expectations, corpus_case["name"])
      document = Enum.find(result["documents"], &(&1["document_id"] == expectation.document_id))

      assert document["status"] == corpus_case["expected_status"],
             "#{corpus_case["name"]}: #{inspect(document, pretty: true)}"

      assert Enum.map(document["classifications"], & &1["classification"]) ==
               corpus_case["expected_classifications"],
             corpus_case["name"]

      if document["status"] == "reconstructed" do
        assert document["candidate_payload"] == expectation.expected_payload,
               corpus_case["name"]
      else
        assert is_nil(document["candidate_payload"]), corpus_case["name"]
      end
    end)

    expected_counts =
      corpus["cases"]
      |> Enum.flat_map(& &1["expected_classifications"])
      |> Enum.frequencies()

    Enum.each(~w(excluded preserved no_op conflict unsupported), fn classification ->
      assert result["classification_counts"][classification] ==
               Map.get(expected_counts, classification, 0)
    end)

    causal = document_result(result, expectations, "deterministic_causal_extension")
    assert Enum.all?(causal["classifications"], &(&1["classification"] == "excluded"))

    ambiguous = document_result(result, expectations, "ambiguous_causal_connector_child")
    assert List.last(ambiguous["classifications"])["classification"] == "conflict"
    assert List.last(ambiguous["classifications"])["reason"] == "causal_authentication_failed"

    adjacent = document_result(result, expectations, "adjacent_connector_run")
    assert Enum.at(adjacent["classifications"], 1)["classification"] == "preserved"

    line_conflict = document_result(result, expectations, "same_line_conflict")

    assert Enum.at(line_conflict["classifications"], 1)["paths"] == [
             "/lines/line-a/amount"
           ]
  end

  test "selection requires the exact authoritative group digest" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()

    assert {:error, error} =
             ScopeResolver.resolve(
               snapshot,
               Map.put(selector, :origin_digest, String.duplicate("0", 64))
             )

    assert error.code == :selected_group_digest_mismatch
  end

  test "an extension child with mismatched root lineage conflicts instead of replaying" do
    %{snapshot: snapshot, selector: selector, expectations: expectations} = corpus_snapshot()
    document_id = expectations["deterministic_causal_extension"].document_id

    child =
      Enum.find(
        snapshot.mutations,
        &(&1.document_id == document_id and &1.mutation_group_id != selector.group_id)
      )

    groups =
      Enum.map(snapshot.groups, fn group ->
        if group.id == child.mutation_group_id do
          group
          |> Map.put(:root_group_id, Ecto.UUID.generate())
          |> reseal_group()
        else
          group
        end
      end)

    {scope_document, result_document} =
      resolve_document(%{snapshot | groups: groups}, selector, document_id)

    assert List.last(scope_document["occurrences"])["causal_authentication_error"] ==
             "causal_authentication_failed"

    assert result_document["status"] == "conflict"

    assert List.last(result_document["classifications"])["reason"] ==
             "causal_authentication_failed"
  end

  test "a selected occurrence with a changed command cannot enter the scope" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()
    [selected | rest] = snapshot.mutations
    tampered = put_in(selected, [:command, "payload", "memo"], "tampered after digest")
    snapshot = %{snapshot | mutations: [tampered | rest]}

    assert {:error, error} = ScopeResolver.resolve(snapshot, selector)
    assert error.code == :selected_mutation_invalid

    assert error.message =~
             "selected mutation #{selected.id} failed immutable integrity validation"

    assert error.reason == "command_digest_invalid"
  end

  test "a selected occurrence requires a reciprocal covered result version" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()
    selected = Enum.find(snapshot.mutations, &(&1.mutation_group_id == selector.group_id))

    versions =
      Enum.map(snapshot.versions, fn version ->
        if version.id == selected.result_version_id do
          %{version | parent_version_id: Ecto.UUID.generate()}
        else
          version
        end
      end)

    assert {:error, error} = ScopeResolver.resolve(%{snapshot | versions: versions}, selector)
    assert error.code == :selected_mutation_invalid

    assert error.message =~
             "selected mutation #{selected.id} failed immutable integrity validation"

    assert error.reason == "result_version_parent_link_invalid"
  end

  test "a later provenance gap is classified unsupported instead of guessed" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()

    later = Enum.find(snapshot.mutations, &(&1.mutation_group_id != selector.group_id))

    mutations =
      Enum.map(snapshot.mutations, fn mutation ->
        if mutation.id == later.id do
          put_in(mutation, [:read_set, "unexpected_dependency"], "hidden")
        else
          mutation
        end
      end)

    assert {:ok, scope} = ScopeResolver.resolve(%{snapshot | mutations: mutations}, selector)
    assert {:ok, result} = ExpenseReconstructor.reconstruct(scope)

    document = Enum.find(result["documents"], &(&1["document_id"] == later.document_id))
    assert document["status"] == "unsupported"
    assert List.last(document["classifications"])["classification"] == "unsupported"
    assert List.last(document["classifications"])["reason"] == "read_set_digest_invalid"
  end

  test "a version payload cannot diverge from its stored canonical hash" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()
    selected = Enum.find(snapshot.mutations, &(&1.mutation_group_id == selector.group_id))

    versions =
      Enum.map(snapshot.versions, fn version ->
        if version.id == selected.result_version_id do
          put_in(version, [:payload, "memo"], "payload changed without hash")
        else
          version
        end
      end)

    assert {:error, error} = ScopeResolver.resolve(%{snapshot | versions: versions}, selector)
    assert error.code == :invalid_snapshot
    assert error.message =~ "ArgumentError:"
    assert error.message =~ "content hash does not match its payload"
  end

  test "authenticated document-type transitions retain their structural rewind meaning" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()
    tenant_id = snapshot.tenant_id
    document_id = Ecto.UUID.generate()
    payload = %{"bill_id" => "rewind-transition", "total_amount" => "100.00"}

    parent_mutation =
      Enum.find(snapshot.mutations, &(&1.mutation_group_id == selector.group_id))

    transition_group =
      group(tenant_id, :extension,
        idempotency_key: "type-transition",
        parent_group_id: selector.group_id,
        root_group_id: selector.group_id
      )

    base =
      tenant_id
      |> version(document_id, 1, payload, nil, nil)
      |> Map.merge(%{
        document_type: "vendor_bill",
        canonical_content_hash: CanonicalContent.hash("vendor_bill", payload),
        payload_hash: Hash.compute_hash(payload),
        latest: false
      })

    result_content_hash = CanonicalContent.hash("finance.vendor_bill", payload)

    transition_authority = %{
      resource_id: :vendor_bill,
      from_document_type: "vendor_bill",
      to_document_type: "finance.vendor_bill"
    }

    command =
      DocumentTypeTransitionCodec.build!(
        transition_authority,
        %{
          id: base.id,
          document_id: document_id,
          document_type: "vendor_bill",
          content_hash: base.canonical_content_hash
        },
        result_content_hash
      )

    mutation_id = Ecto.UUID.generate()
    result_id = Ecto.UUID.generate()

    mutation =
      %{
        id: mutation_id,
        tenant_id: tenant_id,
        schema_version: 1,
        mutation_group_id: transition_group.id,
        group_ordinal: 1,
        document_type: "finance.vendor_bill",
        document_id: document_id,
        document_sequence: 1,
        target_locator: %{
          "resource_id" => "vendor_bill",
          "document_id" => document_id
        },
        operation: :document_type_transition,
        expected_base_version_id: base.id,
        expected_base_content_hash: base.canonical_content_hash,
        result_version_id: result_id,
        result_content_hash: result_content_hash,
        outcome: :version_created,
        causation_mutation_id: parent_mutation.id,
        root_mutation_id: parent_mutation.id,
        command_codec_version: DocumentTypeTransitionCodec.version(),
        event_idempotency_scope: "incident-rewind-document-type-transition",
        event_idempotency_key: "transition",
        command: command,
        read_set:
          DocumentTypeTransitionCodec.read_set(transition_authority, %{
            id: base.id,
            document_id: document_id,
            document_type: "vendor_bill",
            version_sequence: base.version_sequence,
            payload_hash: base.payload_hash,
            content_hash: base.canonical_content_hash,
            provenance_coverage_state: base.provenance_coverage_state
          }),
        write_set: DocumentTypeTransitionCodec.write_set(transition_authority),
        accepted_at: @accepted_at
      }
      |> MutationEnvelope.build!()

    result =
      tenant_id
      |> version(document_id, 2, payload, mutation_id, base.id, id: result_id)
      |> Map.merge(%{
        document_type: "finance.vendor_bill",
        canonical_content_hash: result_content_hash,
        latest: true
      })

    transitioned_snapshot = %{
      snapshot
      | groups: snapshot.groups ++ [transition_group],
        mutations: snapshot.mutations ++ [mutation],
        versions: snapshot.versions ++ [base, result]
    }

    assert {:ok, scope} = ScopeResolver.resolve(transitioned_snapshot, selector)

    transition_document =
      Enum.find(scope["documents"], &(&1["document_id"] == document_id))

    assert [occurrence] = transition_document["occurrences"]
    assert is_nil(occurrence["integrity_error"])
    assert occurrence["original_base"]["document_type"] == "vendor_bill"
    assert occurrence["intended_result"]["document_type"] == "finance.vendor_bill"

    tampered_command =
      mutation.command
      |> Map.put("from_document_type", "invoice")
      |> Map.put("resource_id", "invoice")

    tampered =
      mutation
      |> Map.put(:command, tampered_command)
      |> reseal_mutation()

    assert {:ok, tampered_scope} =
             ScopeResolver.resolve(
               %{transitioned_snapshot | mutations: snapshot.mutations ++ [tampered]},
               selector
             )

    tampered_document =
      Enum.find(tampered_scope["documents"], &(&1["document_id"] == document_id))

    assert [tampered_occurrence] = tampered_document["occurrences"]
    refute tampered_occurrence["excluded"]
    assert tampered_occurrence["causal_authentication_error"] == "causal_authentication_failed"
    assert tampered_occurrence["integrity_error"] == "expected_base_document_link_invalid"
  end

  test "scope and reconstruction digests are independent of snapshot row order" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()

    assert {:ok, scope} = ScopeResolver.resolve(snapshot, selector)
    assert {:ok, reconstruction} = ExpenseReconstructor.reconstruct(scope)

    reordered = %{
      snapshot
      | groups: Enum.reverse(snapshot.groups),
        mutations: Enum.reverse(snapshot.mutations),
        versions: Enum.reverse(snapshot.versions),
        document_guards: Enum.reverse(snapshot.document_guards)
    }

    assert {:ok, reordered_scope} = ScopeResolver.resolve(reordered, selector)
    assert reordered_scope["scope_digest"] == scope["scope_digest"]

    assert {:ok, reordered_reconstruction} = ExpenseReconstructor.reconstruct(reordered_scope)
    assert reordered_reconstruction["result_digest"] == reconstruction["result_digest"]
  end

  test "reconstruction rejects mutation of an already resolved immutable scope" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()
    assert {:ok, scope} = ScopeResolver.resolve(snapshot, selector)

    tampered = put_in(scope, ["selected_group", "connector_key"], "different-connector")

    assert {:error, error} = ExpenseReconstructor.reconstruct(tampered)
    assert error.code == :scope_digest_invalid
  end

  test "tenant mixing fails before group selection" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()
    [version | rest] = snapshot.versions
    snapshot = %{snapshot | versions: [%{version | tenant_id: Ecto.UUID.generate()} | rest]}

    assert {:error, error} = ScopeResolver.resolve(snapshot, selector)
    assert error.code == :cross_tenant_snapshot
  end

  test "selection rejects every unsupported group and occurrence shape" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()

    {not_committed_snapshot, not_committed_selector} =
      selected_group_with(snapshot, selector, %{status: :open})

    {not_connector_snapshot, not_connector_selector} =
      selected_group_with(snapshot, selector, %{group_kind: :ui})

    first_selected =
      Enum.find(snapshot.mutations, &(&1.mutation_group_id == selector.group_id))

    ordinal_gap_snapshot =
      update_mutation(snapshot, first_selected.id, fn mutation ->
        mutation
        |> Map.put(:group_ordinal, 100)
        |> reseal_mutation()
      end)

    empty_snapshot = %{
      snapshot
      | mutations: Enum.reject(snapshot.mutations, &(&1.mutation_group_id == selector.group_id))
    }

    no_effective_snapshot = %{
      snapshot
      | mutations:
          Enum.map(snapshot.mutations, fn mutation ->
            if mutation.mutation_group_id == selector.group_id do
              mutation
              |> Map.merge(%{
                outcome: :no_op,
                result_version_id: nil,
                result_content_hash: nil
              })
              |> reseal_mutation()
            else
              mutation
            end
          end)
    }

    cases = [
      {:selected_group_not_committed, not_committed_snapshot, not_committed_selector},
      {:selected_group_not_connector, not_connector_snapshot, not_connector_selector},
      {:selected_group_ordinal_gap, ordinal_gap_snapshot, selector},
      {:selected_group_empty, empty_snapshot, selector},
      {:selected_group_has_no_effective_mutations, no_effective_snapshot, selector}
    ]

    Enum.each(cases, fn {expected_code, case_snapshot, case_selector} ->
      assert {:error, error} = ScopeResolver.resolve(case_snapshot, case_selector)
      assert error.code == expected_code
    end)
  end

  test "duplicate current heads fail closed" do
    %{snapshot: snapshot, selector: selector, expectations: expectations} = corpus_snapshot()
    document_id = expectations["bad_only"].document_id

    versions =
      Enum.map(snapshot.versions, fn version ->
        if version.document_id == document_id and version.version_sequence == 1 do
          %{version | latest: true}
        else
          version
        end
      end)

    {scope_document, result_document} =
      resolve_document(%{snapshot | versions: versions}, selector, document_id)

    assert scope_document["head_count"] == 2
    assert result_document["status"] == "unsupported"
  end

  test "a current head outside the covered occurrence lineage fails closed" do
    %{snapshot: snapshot, selector: selector, expectations: expectations} = corpus_snapshot()
    document_id = expectations["bad_only"].document_id

    versions =
      Enum.map(snapshot.versions, fn version ->
        if version.document_id == document_id do
          %{version | latest: version.version_sequence == 1}
        else
          version
        end
      end)

    {scope_document, result_document} =
      resolve_document(%{snapshot | versions: versions}, selector, document_id)

    assert scope_document["head_count"] == 1
    assert get_in(scope_document, ["current_head", "version_sequence"]) == 1
    assert result_document["status"] == "unsupported"
  end

  test "a document occurrence sequence gap fails closed" do
    %{snapshot: snapshot, selector: selector, expectations: expectations} = corpus_snapshot()
    document_id = expectations["independent_user_memo"].document_id

    later =
      Enum.find(
        snapshot.mutations,
        &(&1.document_id == document_id and &1.mutation_group_id != selector.group_id)
      )

    snapshot =
      update_mutation(snapshot, later.id, fn mutation ->
        mutation
        |> Map.put(:document_sequence, 3)
        |> reseal_mutation()
      end)

    {scope_document, result_document} = resolve_document(snapshot, selector, document_id)

    assert Enum.map(scope_document["occurrences"], & &1["document_sequence"]) == [1, 3]
    assert result_document["status"] == "unsupported"
  end

  test "a retained occurrence whose base is not the prior occurrence result conflicts" do
    %{snapshot: snapshot, selector: selector, expectations: expectations} = corpus_snapshot()
    document_id = expectations["independent_user_memo"].document_id

    selected =
      Enum.find(
        snapshot.mutations,
        &(&1.document_id == document_id and &1.mutation_group_id == selector.group_id)
      )

    later =
      Enum.find(
        snapshot.mutations,
        &(&1.document_id == document_id and &1.mutation_group_id != selector.group_id)
      )

    selected_result = Enum.find(snapshot.versions, &(&1.id == selected.result_version_id))
    sibling_base = %{selected_result | id: Ecto.UUID.generate(), mutation_id: nil, latest: false}

    read_set = put_in(later.read_set, ["document_head", "version_id"], sibling_base.id)

    changed_later =
      later
      |> Map.merge(%{
        expected_base_version_id: sibling_base.id,
        expected_base_content_hash: sibling_base.canonical_content_hash,
        read_set: read_set
      })
      |> reseal_mutation()

    mutations =
      Enum.map(snapshot.mutations, fn mutation ->
        if mutation.id == later.id, do: changed_later, else: mutation
      end)

    versions =
      Enum.map(snapshot.versions, fn version ->
        if version.id == later.result_version_id do
          %{version | parent_version_id: sibling_base.id}
        else
          version
        end
      end)

    snapshot = %{snapshot | mutations: mutations, versions: [sibling_base | versions]}
    {_scope_document, result_document} = resolve_document(snapshot, selector, document_id)

    assert result_document["status"] == "conflict"

    assert List.last(result_document["classifications"])["reason"] ==
             "causal_sequence_base_mismatch"
  end

  test "an unknown retained mutation outcome is unsupported" do
    %{snapshot: snapshot, selector: selector, expectations: expectations} = corpus_snapshot()
    document_id = expectations["independent_user_memo"].document_id

    selected =
      Enum.find(
        snapshot.mutations,
        &(&1.document_id == document_id and &1.mutation_group_id == selector.group_id)
      )

    later =
      Enum.find(
        snapshot.mutations,
        &(&1.document_id == document_id and &1.mutation_group_id != selector.group_id)
      )

    snapshot =
      snapshot
      |> update_mutation(later.id, fn mutation ->
        mutation
        |> Map.put(:outcome, :superseded)
        |> reseal_mutation()
      end)
      |> then(fn changed_snapshot ->
        versions =
          Enum.map(changed_snapshot.versions, fn version ->
            if version.document_id == document_id do
              %{version | latest: version.id == selected.result_version_id}
            else
              version
            end
          end)

        %{changed_snapshot | versions: versions}
      end)

    {_scope_document, result_document} = resolve_document(snapshot, selector, document_id)

    assert result_document["status"] == "unsupported"

    assert List.last(result_document["classifications"])["reason"] ==
             "mutation_outcome_unsupported"
  end

  test "correction requirement uses canonical content equivalence" do
    %{snapshot: snapshot, selector: selector, expectations: expectations} = corpus_snapshot()
    document_id = expectations["later_good_restores_original"].document_id
    assert {:ok, scope} = ScopeResolver.resolve(snapshot, selector)

    documents =
      Enum.map(scope["documents"], fn document ->
        if document["document_id"] == document_id do
          current_head = document["current_head"]
          payload = current_head["payload"]

          metadata =
            payload["metadata"]
            |> Map.put("backfill", %{
              "provenance" => %{"mutation_id" => "presentation-only"}
            })

          Map.put(document, "current_head", %{
            current_head
            | "payload" => Map.put(payload, "metadata", metadata)
          })
        else
          document
        end
      end)

    scope = scope |> Map.put("documents", documents) |> rehash_scope()
    assert {:ok, result} = ExpenseReconstructor.reconstruct(scope)

    document = Enum.find(result["documents"], &(&1["document_id"] == document_id))
    assert document["candidate_content_hash"] == document["current_head_content_hash"]
    refute document["correction_required"]
  end

  test "invalid scope diagnostics retain the rescued exception module" do
    %{snapshot: snapshot, selector: selector} = corpus_snapshot()
    assert {:ok, scope} = ScopeResolver.resolve(snapshot, selector)

    invalid_scope = scope |> Map.put("documents", [42]) |> rehash_scope()

    assert {:error, error} = ExpenseReconstructor.reconstruct(invalid_scope)
    assert error.code == :invalid_scope
    assert error.message =~ ~r/^[A-Za-z][A-Za-z0-9_.]+: /
  end

  defp selected_group_with(snapshot, selector, changes) do
    selected = Enum.find(snapshot.groups, &(&1.id == selector.group_id))

    changed =
      selected
      |> Map.merge(changes)
      |> reseal_group()

    groups = Enum.map(snapshot.groups, &if(&1.id == selected.id, do: changed, else: &1))

    {%{snapshot | groups: groups}, %{selector | origin_digest: changed.origin_digest}}
  end

  defp reseal_group(group) do
    group = Map.put(group, :request_digest, Digest.group_request(group))
    Map.put(group, :origin_digest, Digest.group_origin(group))
  end

  defp update_mutation(snapshot, mutation_id, update) do
    mutations =
      Enum.map(snapshot.mutations, fn mutation ->
        if mutation.id == mutation_id, do: update.(mutation), else: mutation
      end)

    %{snapshot | mutations: mutations}
  end

  defp reseal_mutation(mutation) do
    component_version = mutation.component_digest_codec_version

    target_locator_digest =
      if mutation.target_locator do
        Digest.component("target-locator", mutation.target_locator, 8_192, component_version)
      end

    mutation =
      mutation
      |> Map.put(:target_locator_digest, target_locator_digest)
      |> Map.put(
        :command_digest,
        Digest.component("command", mutation.command, 262_144, component_version)
      )
      |> Map.put(
        :read_set_digest,
        Digest.component("read-set", mutation.read_set, 262_144, component_version)
      )
      |> Map.put(
        :write_set_digest,
        Digest.component("write-set", mutation.write_set, 262_144, component_version)
      )

    mutation =
      Map.put(
        mutation,
        :intent_digest,
        Digest.mutation_intent(mutation, mutation.intent_digest_codec_version)
      )

    Map.put(
      mutation,
      :mutation_digest,
      Digest.mutation(mutation, mutation.mutation_digest_codec_version)
    )
  end

  defp resolve_document(snapshot, selector, document_id) do
    {:ok, scope} = ScopeResolver.resolve(snapshot, selector)
    {:ok, result} = ExpenseReconstructor.reconstruct(scope)

    {
      Enum.find(scope["documents"], &(&1["document_id"] == document_id)),
      Enum.find(result["documents"], &(&1["document_id"] == document_id))
    }
  end

  defp rehash_scope(scope) do
    body = Map.drop(scope, ["scope_digest", "scope_digest_codec_version"])
    Map.put(scope, "scope_digest", CanonicalJSON.sha256(body))
  end

  defp corpus_snapshot do
    corpus =
      Path.expand(
        "../../../fixtures/incident_rewind/expense_golden_corpus.json",
        __DIR__
      )
      |> File.read!()
      |> Jason.decode!()

    tenant_id = Ecto.UUID.generate()

    selected_group =
      group(tenant_id, :connector,
        connector_connection_id: corpus["common_base"]["connection_id"],
        idempotency_key: "selected-bad-connector-run"
      )

    initial = %{
      groups: [selected_group],
      mutations: [],
      versions: [],
      document_guards: [],
      expectations: %{}
    }

    built =
      corpus["cases"]
      |> Enum.with_index(1)
      |> Enum.reduce(initial, fn {corpus_case, selected_ordinal}, state ->
        build_case(
          state,
          corpus["common_base"],
          corpus_case,
          tenant_id,
          selected_group,
          selected_ordinal
        )
      end)

    control_document_id = Ecto.UUID.generate()

    control_payload =
      corpus["common_base"]
      |> Map.put("source_id", "unaffected-control")

    control = version(tenant_id, control_document_id, 1, control_payload, nil, nil)
    versions = mark_current_heads([control | built.versions])

    %{
      corpus: corpus,
      selector: %{group_id: selected_group.id, origin_digest: selected_group.origin_digest},
      snapshot: %{
        tenant_id: tenant_id,
        groups: built.groups,
        mutations: built.mutations,
        versions: versions,
        document_guards: built.document_guards
      },
      expectations: built.expectations
    }
  end

  # The corpus builder covers all supported and fail-closed scenario switches.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp build_case(
         state,
         common_base,
         corpus_case,
         tenant_id,
         selected_group,
         selected_ordinal
       ) do
    name = corpus_case["name"]
    document_id = Ecto.UUID.generate()

    base_payload =
      common_base
      |> Map.put("source_id", name)
      |> Map.merge(corpus_case["base_changes"] || %{})

    created_by_bad? = corpus_case["created_by_bad"] == true
    selected_no_op? = corpus_case["selected_no_op"] == true

    base =
      if created_by_bad? do
        nil
      else
        version(tenant_id, document_id, 1, base_payload, nil, nil)
      end

    selected_payload = Map.merge(base_payload, corpus_case["bad_changes"] || %{})

    {selected_mutation, selected_result} =
      occurrence(
        selected_group,
        selected_ordinal,
        1,
        document_id,
        base,
        selected_payload,
        if(selected_no_op?, do: :no_op, else: :version_created)
      )

    current = selected_result || base

    case_state = %{
      state
      | mutations: state.mutations ++ [selected_mutation],
        versions: state.versions ++ Enum.reject([base, selected_result], &is_nil/1)
    }

    {case_state, _current, _sequence} =
      corpus_case
      |> Map.get("later", [])
      |> Enum.reduce({case_state, current, 2}, fn later, {acc, head, document_sequence} ->
        group_kind = String.to_existing_atom(later["group_kind"])
        causal? = later["causal"] == true

        later_group =
          group(tenant_id, group_kind,
            connector_connection_id:
              if(group_kind == :connector, do: common_base["connection_id"]),
            idempotency_key: "#{name}-later-#{document_sequence}",
            parent_group_id: if(causal?, do: selected_group.id),
            root_group_id: if(causal?, do: selected_group.id)
          )

        payload = Map.merge(head.payload, later["changes"] || %{})

        {mutation, result} =
          occurrence(
            later_group,
            1,
            document_sequence,
            document_id,
            head,
            payload,
            :version_created,
            causation_mutation_id: if(causal?, do: selected_mutation.id),
            root_mutation_id: if(causal?, do: selected_mutation.id)
          )

        next = %{
          acc
          | groups: acc.groups ++ [later_group],
            mutations: acc.mutations ++ [mutation],
            versions: acc.versions ++ [result]
        }

        {next, result, document_sequence + 1}
      end)

    guard =
      %{
        tenant_id: tenant_id,
        document_id: document_id,
        period_status: :open,
        payment_or_application_ids: [],
        tombstone_or_delete: false,
        coverage_complete: true
      }
      |> merge_guard_changes(corpus_case["guard_changes"] || %{})

    expected_payload = Map.merge(base_payload, corpus_case["expected_changes"] || %{})

    %{
      case_state
      | document_guards: case_state.document_guards ++ [guard],
        expectations:
          Map.put(case_state.expectations, name, %{
            document_id: document_id,
            expected_payload: expected_payload
          })
    }
  end

  # The occurrence fixture mirrors the complete immutable mutation envelope.
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp occurrence(
         group,
         group_ordinal,
         document_sequence,
         document_id,
         base,
         payload,
         outcome,
         opts \\ []
       ) do
    target_locator = Expense.target_locator!(payload)
    command = Expense.build!(payload, base && base.payload)
    mutation_id = Ecto.UUID.generate()
    result_version_id = if(outcome == :version_created, do: Ecto.UUID.generate())

    result_content_hash =
      if(result_version_id, do: CanonicalContent.hash(@document_type, payload))

    mutation =
      %{
        id: mutation_id,
        tenant_id: group.tenant_id,
        schema_version: 1,
        mutation_group_id: group.id,
        group_ordinal: group_ordinal,
        document_type: @document_type,
        document_id: document_id,
        document_sequence: document_sequence,
        target_locator: target_locator,
        operation: if(base, do: :replace, else: :create),
        expected_base_version_id: base && base.id,
        expected_base_content_hash: base && base.canonical_content_hash,
        result_version_id: result_version_id,
        result_content_hash: result_content_hash,
        outcome: outcome,
        causation_mutation_id: Keyword.get(opts, :causation_mutation_id),
        root_mutation_id: Keyword.get(opts, :root_mutation_id),
        command_codec_version: Expense.version(),
        event_idempotency_scope: "golden-corpus-expense",
        event_idempotency_key: "#{group.id}:#{group_ordinal}",
        command: command,
        read_set: Expense.read_set(target_locator, base),
        write_set: Expense.write_set(command, base && base.payload),
        accepted_at: @accepted_at
      }
      |> MutationEnvelope.build!()

    result =
      if result_version_id do
        version(
          group.tenant_id,
          document_id,
          (base && base.version_sequence + 1) || 1,
          payload,
          mutation_id,
          base && base.id,
          id: result_version_id
        )
      end

    {mutation, result}
  end

  defp group(tenant_id, group_kind, opts) do
    {idempotency_scope, idempotency_key_hash} =
      Digest.idempotency("incident-rewind-golden", Keyword.fetch!(opts, :idempotency_key))

    attrs = %{
      id: Ecto.UUID.generate(),
      tenant_id: tenant_id,
      schema_version: 1,
      group_kind: group_kind,
      status: :committed,
      initiator_kind: if(group_kind == :ui, do: :user, else: :system),
      initiator_id: "golden-oracle",
      executor_kind: group_kind,
      executor_id: "golden-oracle",
      executor_version: "1",
      executor_digest: String.duplicate("e", 64),
      connector_key: if(group_kind == :connector, do: "quickbooks_online"),
      connector_connection_id: Keyword.get(opts, :connector_connection_id),
      extension_id: if(group_kind == :connector, do: Ecto.UUID.generate()),
      extension_version_id: if(group_kind == :connector, do: Ecto.UUID.generate()),
      extension_digest: if(group_kind == :connector, do: String.duplicate("e", 64)),
      import_job_id: if(group_kind == :connector, do: Ecto.UUID.generate()),
      idempotency_scope: idempotency_scope,
      idempotency_key_hash: idempotency_key_hash,
      parent_group_id: Keyword.get(opts, :parent_group_id),
      root_group_id: Keyword.get(opts, :root_group_id),
      accepted_at: @accepted_at,
      finalized_at: @accepted_at,
      request_digest_codec_version: Digest.group_version(),
      origin_digest_codec_version: Digest.group_version()
    }

    attrs = Map.put(attrs, :request_digest, Digest.group_request(attrs))
    attrs = Map.put(attrs, :origin_digest, Digest.group_origin(attrs))
    attrs
  end

  defp version(
         tenant_id,
         document_id,
         version_sequence,
         payload,
         mutation_id,
         parent_version_id,
         opts \\ []
       ) do
    %{
      id: Keyword.get(opts, :id, Ecto.UUID.generate()),
      tenant_id: tenant_id,
      document_id: document_id,
      document_type: @document_type,
      version_sequence: version_sequence,
      parent_version_id: parent_version_id,
      mutation_id: mutation_id,
      canonical_content_hash: CanonicalContent.hash(@document_type, payload),
      canonical_content_hash_version: CanonicalContent.version(),
      provenance_coverage_state: if(mutation_id, do: :covered, else: :legacy_unattributed),
      provenance_coverage_reason: nil,
      payload: payload,
      latest: false
    }
  end

  defp mark_current_heads(versions) do
    head_ids =
      versions
      |> Enum.group_by(& &1.document_id)
      |> Map.new(fn {document_id, document_versions} ->
        head = Enum.max_by(document_versions, & &1.version_sequence)
        {document_id, head.id}
      end)

    Enum.map(versions, fn version ->
      %{version | latest: head_ids[version.document_id] == version.id}
    end)
  end

  defp merge_guard_changes(guard, changes) do
    Enum.reduce(changes, guard, fn
      {"period_status", value}, acc ->
        Map.put(acc, :period_status, String.to_existing_atom(value))

      {"payment_or_application_ids", value}, acc ->
        Map.put(acc, :payment_or_application_ids, value)

      {"tombstone_or_delete", value}, acc ->
        Map.put(acc, :tombstone_or_delete, value)

      {"coverage_complete", value}, acc ->
        Map.put(acc, :coverage_complete, value)
    end)
  end

  defp document_result(result, expectations, name) do
    document_id = expectations[name].document_id
    Enum.find(result["documents"], &(&1["document_id"] == document_id))
  end
end
