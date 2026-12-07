# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.ResourceConformance do
  @moduledoc """
  Shared assertions for registered provenance resource-writer test scenarios.

  The harness consumes effects produced by real resource workflows. It owns only
  invariants that are common to every registered resource; resource-specific
  lifecycle, line, allocation, dependency, and causal semantics stay in focused
  tests.
  """

  import Ecto.Query
  import ExUnit.Assertions

  alias Backfill.Provenance.{
    HookExecutionEvidence,
    ResourceAdapter,
    ResourceCodec,
    ResourceContract,
    ResourceWriter
  }

  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    LedgerMutationGroup,
    PolicyRun
  }

  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.Workers.RunPoliciesWorker

  @doc "Asserts the complete codec/adapter/spec/writer and compiled-reactor binding."
  def assert_registered_contract!(spec) do
    codec = spec.codec()
    adapter = spec.adapter()

    assert :ok = ResourceContract.validate_spec(spec)
    assert :ok = ResourceContract.validate_callbacks(codec, ResourceCodec)
    assert :ok = ResourceContract.validate_callbacks(adapter, ResourceAdapter)
    assert spec.writer() == ResourceWriter
    assert codec.id() == spec.document_type()
    assert adapter.document_type() == spec.document_type()
    assert adapter.resource() == spec.resource()

    retained = codec.retained_versions()
    replayable = codec.replayable_versions()
    authenticated = codec.authenticated_versions()

    assert retained != []
    assert retained == retained |> Enum.uniq() |> Enum.sort()
    assert Enum.all?(retained, &(is_integer(&1) and &1 > 0))
    assert replayable -- retained == []
    assert authenticated -- retained == []

    entrypoint = spec.reactor_entrypoint()
    assert spec.reactor().__resource_writer_step__() == entrypoint
    assert entrypoint.module == Backfill.Provenance.ResourceWriterStep
    assert entrypoint.function == :dispatch
  end

  @doc """
  Asserts retry, equal-state no-op, A-B-A parentage, exact/stale base behavior,
  reciprocal evidence, authenticated hook evidence, and one policy enqueue per
  effective version.
  """
  def assert_occurrence_history!(%{tenant_id: tenant_id} = history) do
    Repo.with_tenant(tenant_id, fn -> check_occurrence_history!(history) end)
  end

  defp check_occurrence_history!(%{
         spec: spec,
         tenant_id: tenant_id,
         first: first,
         retry: retry,
         equal: equal,
         changed: changed,
         restored: restored,
         stale_result: stale_result,
         policy_jobs: policy_jobs
       }) do
    assert retry.document_id == first.document_id
    assert retry.mutation_id == first.mutation_id
    assert retry.document_version_id == first.document_version_id

    version1 = Repo.get!(CanonicalVersion, first.document_version_id)
    version2 = Repo.get!(CanonicalVersion, changed.document_version_id)
    version3 = Repo.get!(CanonicalVersion, restored.document_version_id)

    mutation1 = Repo.get!(CanonicalMutation, first.mutation_id)
    equal_mutation = Repo.get!(CanonicalMutation, equal.mutation_id)
    changed_mutation = Repo.get!(CanonicalMutation, changed.mutation_id)
    restored_mutation = Repo.get!(CanonicalMutation, restored.mutation_id)

    assert equal.mutation_outcome == :no_op
    assert equal.document_version_id == version1.id
    assert equal_mutation.outcome == :no_op
    assert equal_mutation.expected_base_version_id == version1.id
    assert equal_mutation.result_version_id == nil
    assert equal_mutation.result_content_hash == nil

    assert version2.parent_version_id == version1.id
    assert version3.parent_version_id == version2.id
    assert version3.id != version1.id
    assert version3.canonical_content_hash == version1.canonical_content_hash

    assert [version1.version_sequence, version2.version_sequence, version3.version_sequence] ==
             [1, 2, 3]

    assert [version1.latest, version2.latest, version3.latest] == [false, false, true]
    assert first.document_id == changed.document_id
    assert changed.document_id == restored.document_id

    assert_reciprocal!(mutation1, version1)
    assert_reciprocal!(changed_mutation, version2)
    assert_reciprocal!(restored_mutation, version3)

    for mutation <- [mutation1, equal_mutation, changed_mutation, restored_mutation] do
      assert mutation.document_type == spec.document_type()
      assert mutation.document_id == first.document_id

      assert HookExecutionEvidence.authenticates_stored?(
               mutation.command,
               mutation.read_set,
               mutation.command_codec_version
             )
    end

    assert {:error, _reason} = stale_result
    assert inspect(stale_result) =~ "stale_expected_base"

    mutations =
      CanonicalMutation
      |> where(
        [mutation],
        mutation.tenant_id == ^tenant_id and mutation.document_id == ^first.document_id
      )
      |> order_by([mutation], asc: mutation.group_ordinal)
      |> Repo.all()

    assert Enum.map(mutations, & &1.group_ordinal) == [1, 2, 3, 4, 5]
    assert Enum.map(mutations, & &1.document_sequence) == [1, 2, 3, 4, 5]

    assert Enum.map(mutations, & &1.outcome) == [
             :version_created,
             :no_op,
             :version_created,
             :version_created,
             :rejected
           ]

    stale_mutation = List.last(mutations)
    assert stale_mutation.reason_code == "stale_expected_base"
    assert stale_mutation.expected_base_version_id == version1.id
    assert stale_mutation.result_version_id == nil

    group_ids = mutations |> Enum.map(& &1.mutation_group_id) |> Enum.uniq()
    assert [group_id] = group_ids

    assert %LedgerMutationGroup{status: :open, tenant_id: ^tenant_id} =
             Repo.get!(LedgerMutationGroup, group_id)

    assert count(CanonicalVersion, tenant_id, first.document_id) == 3
    assert length(mutations) == 5

    effective_version_ids = MapSet.new([version1.id, version2.id, version3.id])

    assert policy_jobs
           |> Enum.map(& &1.args["version_id"])
           |> MapSet.new() == effective_version_ids

    assert length(policy_jobs) == 3
  end

  @doc "Asserts an append-only tombstone and same-command retry convergence."
  def assert_tombstone!(%{base_version: base} = tombstone) do
    Repo.with_tenant(base.tenant_id, fn -> check_tombstone!(tombstone) end)
  end

  defp check_tombstone!(%{
         spec: spec,
         semantic_action: semantic_action,
         operation: operation,
         base_version: base_version,
         result: result,
         retry: retry
       }) do
    version = Repo.get!(CanonicalVersion, result.document_version_id)
    mutation = Repo.get!(CanonicalMutation, result.mutation_id)

    assert retry.document_id == result.document_id
    assert retry.document_version_id == result.document_version_id
    assert retry.mutation_id == result.mutation_id
    assert version.version_type == :tombstone
    assert version.parent_version_id == base_version.id
    assert mutation.operation == operation
    assert mutation.command["semantic_action"] == Atom.to_string(semantic_action)
    assert mutation.command["hook_execution"] == mutation.read_set["hook_execution"]
    assert mutation.result_version_id == version.id
    assert version.mutation_id == mutation.id
    assert spec.adapter().get_document(version.tenant_id, result.document_id)
  end

  @doc "Runs one accepted policy effect twice and asserts one run and one journal."
  def assert_exactly_once_effect!(tenant_id, version_id) do
    version = Repo.with_tenant(tenant_id, fn -> Repo.get!(CanonicalVersion, version_id) end)

    job = %Oban.Job{
      args: %{
        "tenant_id" => tenant_id,
        "version_id" => version_id,
        "mutation_id" => version.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(job)
    assert :ok = RunPoliciesWorker.perform(job)

    Repo.with_tenant(tenant_id, fn ->
      runs =
        PolicyRun
        |> where(
          [run],
          run.tenant_id == ^tenant_id and run.canonical_document_version_id == ^version_id
        )
        |> Repo.all()

      assert [%PolicyRun{status: :completed, journal_entry_id: journal_entry_id}] = runs
      assert is_binary(journal_entry_id)

      assert JournalEntry
             |> where(
               [entry],
               entry.tenant_id == ^tenant_id and
                 entry.canonical_document_version_id == ^version_id
             )
             |> Repo.aggregate(:count, :id) == 1
    end)
  end

  @doc "Returns the tenant-scoped state used to prove transaction rollback."
  def snapshot(spec, tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      %{
        documents: tenant_count(spec.resource(), tenant_id),
        groups: tenant_count(LedgerMutationGroup, tenant_id),
        mutations: tenant_count(CanonicalMutation, tenant_id),
        versions: tenant_count(CanonicalVersion, tenant_id),
        policy_jobs:
          Oban.Job
          |> where(
            [job],
            job.worker == "Backfill.Workers.RunPoliciesWorker" and
              fragment("?->>'tenant_id' = ?", job.args, ^tenant_id)
          )
          |> Repo.aggregate(:count, :id)
      }
    end)
  end

  @doc "Asserts that a failed writer attempt changed none of the tracked atomic state."
  def assert_rolled_back!(before, spec, tenant_id, result) do
    assert {:error, _reason} = result
    assert snapshot(spec, tenant_id) == before
  end

  defp assert_reciprocal!(mutation, version) do
    assert mutation.outcome == :version_created
    assert mutation.result_version_id == version.id
    assert mutation.result_content_hash == version.canonical_content_hash
    assert version.mutation_id == mutation.id
  end

  defp count(resource, tenant_id, document_id) do
    resource
    |> where(
      [record],
      record.tenant_id == ^tenant_id and record.document_id == ^document_id
    )
    |> Repo.aggregate(:count, :id)
  end

  defp tenant_count(resource, tenant_id) do
    resource
    |> where([record], record.tenant_id == ^tenant_id)
    |> Repo.aggregate(:count, :id)
  end
end
