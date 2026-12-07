# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.PolicyFailureRetry do
  @moduledoc """
  Accepts and executes the visible inbox retry for one exact failed policy run.

  The accepted worker identity is content addressed from the task, failed run,
  canonical version, originating mutation/group, policy input, actor request,
  and resolved policy configuration. Worker execution locks and revalidates the
  same authority before retrying only the selected policy.
  """

  import Ecto.Query

  alias Backfill.Accounts.User
  alias Backfill.Actor
  alias Backfill.Domains.Inbox
  alias Backfill.LedgerCI.{CanonicalJSON, ExecutionManifests, SnapshotTransaction}
  alias Backfill.Policies.{Config, Engine, Registry, Transition}
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    ExecutionManifest,
    LedgerMutationGroup,
    PolicyRun,
    Tenant,
    TenantUser
  }

  alias Backfill.Resources.Inbox.Task
  alias Backfill.TenantContext
  alias Backfill.Workers.PolicyFailureRetryWorker

  @schema_version 1
  @metadata_key "policy_failure_retry_evidence"

  @doc "Queues an authenticated, idempotent retry for one selected policy-failure task."
  def enqueue(tenant, task_id, actor, request_identity)
      when is_binary(task_id) and is_map(request_identity) do
    tenant_id = tenant.id

    with :ok <- validate_actor(actor, tenant_id),
         :ok <- validate_request_identity(request_identity) do
      retry_transaction(tenant_id, fn ->
        accept_retry(tenant_id, task_id, actor, request_identity)
      end)
    end
  end

  def enqueue(_tenant, _task_id, _actor, _request_identity),
    do: {:error, :policy_retry_request_invalid}

  @doc false
  def execute(
        %{
          "schema_version" => @schema_version,
          "tenant_id" => tenant_id,
          "task_id" => _task_id,
          "policy_run_id" => _run_id,
          "canonical_version_id" => version_id,
          "mutation_id" => _mutation_id,
          "mutation_group_id" => _group_id,
          "policy_id" => _policy_id,
          "evidence_digest" => _evidence_digest,
          "actor_user_id" => _actor_user_id,
          "actor_tenant_user_id" => _actor_tenant_user_id
        } = args
      ) do
    # This lookup selects the serialization key only. The task, version, actor,
    # and accepted evidence are still locked and authenticated inside the snapshot.
    document_id =
      Repo.with_tenant(tenant_id, fn ->
        Repo.one(
          from(version in CanonicalVersion,
            where: version.tenant_id == ^tenant_id and version.id == ^version_id,
            select: version.document_id
          )
        )
      end)

    if is_binary(document_id) do
      execute = fn -> execute_locked(args) end

      Transition.with_document_lock(tenant_id, document_id, fn ->
        retry_transaction(tenant_id, execute)
      end)
    else
      {:error, :policy_retry_authority_missing}
    end
  end

  def execute(_args), do: {:error, :policy_retry_job_identity_invalid}

  @doc "Validates the persisted policy retry evidence digest."
  def valid_evidence?(%{
        "kind" => "policy_failure_retry",
        "schema_version" => @schema_version,
        "state" => state,
        "digest" => digest
      })
      when is_map(state) and is_binary(digest) do
    digest == CanonicalJSON.sha256(%{"policy_failure_retry" => state})
  end

  def valid_evidence?(_evidence), do: false

  defp accept_retry(tenant_id, task_id, actor, request_identity) do
    with {:ok, actor} <-
           reconstruct_actor(tenant_id, Actor.user_id(actor), Actor.tenant_user_id(actor)),
         {:ok, authority} <- load_authority(tenant_id, task_id),
         {:ok, evidence} <- accepted_evidence(authority, actor, request_identity),
         {:ok, task} <- persist_evidence(authority.task, evidence, actor, tenant_id) do
      Oban.insert(PolicyFailureRetryWorker.new(job_args(task, evidence)))
    end
  end

  defp execute_locked(
         %{
           "tenant_id" => tenant_id,
           "task_id" => task_id,
           "policy_run_id" => run_id,
           "canonical_version_id" => version_id,
           "mutation_id" => mutation_id,
           "mutation_group_id" => group_id,
           "policy_id" => policy_id,
           "evidence_digest" => evidence_digest,
           "actor_user_id" => actor_user_id,
           "actor_tenant_user_id" => actor_tenant_user_id
         } = args
       ) do
    with {:ok, actor} <- reconstruct_actor(tenant_id, actor_user_id, actor_tenant_user_id),
         %Task{} = task <- lock_task(tenant_id, task_id),
         {:ok, evidence} <- persisted_evidence(task, evidence_digest),
         :ok <- validate_job_identity(args, evidence, actor),
         :continue <- completed_retry(task, evidence_digest),
         {:ok, authority} <- load_authority(tenant_id, task_id),
         true <- authority.run.id == run_id,
         true <- authority.version.id == version_id,
         true <- authority.mutation.id == mutation_id,
         true <- authority.group.id == group_id,
         true <- authority.run.policy_id == policy_id,
         true <- evidence_matches_authority?(evidence, authority, actor),
         {:ok, result} <-
           Engine.retry_failed_run_exact(
             authority.version,
             authority.run,
             authority.policy_meta,
             evidence["state"]["accepted_components"]
           ),
         :ok <- successful_retry?(result),
         :ok <- execute_probe(authority, result),
         {:ok, _resolved} <- resolve_task(task, actor, tenant_id, evidence_digest) do
      :ok
    else
      :already_completed -> :ok
      nil -> {:error, :policy_retry_authority_missing}
      false -> {:error, :policy_retry_evidence_changed}
      {:error, _reason} = error -> error
    end
  end

  defp load_authority(tenant_id, task_id) do
    with %Task{} = task <- lock_task(tenant_id, task_id),
         :ok <- validate_task(task),
         %PolicyRun{} = run <- lock_run(tenant_id, task.source_id),
         :ok <- validate_task_run(task, run),
         %CanonicalVersion{} = version <-
           lock_version(tenant_id, run.canonical_document_version_id),
         :ok <- validate_version(run, version),
         %CanonicalMutation{} = mutation <- lock_mutation(tenant_id, version.mutation_id),
         :ok <- validate_mutation(version, mutation),
         %LedgerMutationGroup{} = group <- lock_group(tenant_id, mutation.mutation_group_id),
         :ok <- validate_group(mutation, group),
         %ExecutionManifest{} = failed_manifest <-
           lock_manifest(tenant_id, run.manifest_hash),
         {:ok, policy_meta} <- policy_meta(version, run.policy_id),
         %Tenant{} = tenant <- lock_tenant(tenant_id),
         posting_mode <- Config.get_posting_mode(policy_meta, tenant, version.document_type),
         resolved <- ExecutionManifests.resolve(version, policy_meta, tenant, posting_mode) do
      {:ok,
       %{
         task: task,
         run: run,
         version: version,
         mutation: mutation,
         group: group,
         failed_manifest: failed_manifest,
         policy_meta: policy_meta,
         tenant: tenant,
         resolved: resolved
       }}
    else
      nil -> {:error, :policy_retry_authority_missing}
      {:error, _reason} = error -> error
    end
  end

  defp accepted_evidence(authority, actor, request_identity) do
    case Map.get(authority.task.metadata || %{}, @metadata_key) do
      nil ->
        {:ok, build_evidence(authority, actor, request_identity)}

      evidence when is_map(evidence) ->
        stored_actor = get_in(evidence, ["state", "actor"])

        same_request? =
          stored_actor == %{
            "user_id" => Actor.user_id(actor),
            "tenant_user_id" => Actor.tenant_user_id(actor),
            "request_id" => request_identity.request_id,
            "session_digest" => request_identity.session_digest
          }

        if valid_evidence?(evidence) and same_request? and
             evidence_matches_authority?(evidence, authority, actor),
           do: {:ok, evidence},
           else: {:error, :policy_retry_already_accepted}
    end
  end

  defp build_evidence(authority, actor, request_identity) do
    components = authority.resolved.components

    state = %{
      "tenant_id" => authority.tenant.id,
      "task" => task_snapshot(authority.task),
      "failed_policy_run" => %{
        "id" => authority.run.id,
        "policy_id" => authority.run.policy_id,
        "canonical_document_id" => authority.run.canonical_document_id,
        "canonical_version_id" => authority.run.canonical_document_version_id,
        "manifest_hash" => authority.run.manifest_hash,
        "posting_mode" => Atom.to_string(authority.run.posting_mode),
        "error_digest" => CanonicalJSON.sha256(authority.run.error || %{})
      },
      "canonical_version" => %{
        "id" => authority.version.id,
        "document_id" => authority.version.document_id,
        "document_type" => authority.version.document_type,
        "version_sequence" => authority.version.version_sequence,
        "payload_hash" => authority.version.payload_hash,
        "canonical_content_hash" => authority.version.canonical_content_hash,
        "latest" => authority.version.latest,
        "policy_input_digest" => policy_input_digest(authority.version)
      },
      "origin" => %{
        "mutation_id" => authority.mutation.id,
        "mutation_digest" => authority.mutation.mutation_digest,
        "event_idempotency_scope" => authority.mutation.event_idempotency_scope,
        "event_idempotency_key_hash" => authority.mutation.event_idempotency_key_hash,
        "group_ordinal" => authority.mutation.group_ordinal,
        "mutation_group_id" => authority.group.id,
        "group_origin_digest" => authority.group.origin_digest,
        "group_request_digest" => authority.group.request_digest,
        "group_executor_digest" => authority.group.executor_digest,
        "group_status" => Atom.to_string(authority.group.status)
      },
      "failed_components" => %{
        "composite_hash" => authority.failed_manifest.composite_hash,
        "config_hash" => authority.failed_manifest.config_hash,
        "code_hash" => authority.failed_manifest.code_hash,
        "clock_hash" => authority.failed_manifest.clock_hash
      },
      "accepted_components" => %{
        "config_hash" => components.config_hash,
        "clock_hash" => components.clock_hash,
        "policy_module" => components.code_component["policy_module"],
        "release_stripped_code_component" =>
          ExecutionManifests.release_stripped_code_component(components.code_component),
        "release_stripped_code_hash" =>
          ExecutionManifests.release_stripped_code_hash(components.code_component),
        "accepted_release_digest" => components.code_component["release_digest"]
      },
      "actor" => %{
        "user_id" => Actor.user_id(actor),
        "tenant_user_id" => Actor.tenant_user_id(actor),
        "request_id" => request_identity.request_id,
        "session_digest" => request_identity.session_digest
      },
      "worker" => %{
        "module" => inspect(PolicyFailureRetryWorker),
        "schema_version" => @schema_version,
        "idempotency_key" =>
          CanonicalJSON.sha256(%{
            "task_id" => authority.task.id,
            "policy_run_id" => authority.run.id,
            "version_id" => authority.version.id,
            "config_hash" => components.config_hash
          })
      }
    }

    %{
      "kind" => "policy_failure_retry",
      "schema_version" => @schema_version,
      "state" => state,
      "digest" => CanonicalJSON.sha256(%{"policy_failure_retry" => state})
    }
  end

  defp persist_evidence(task, evidence, actor, tenant_id) do
    metadata = Map.put(task.metadata || %{}, @metadata_key, evidence)
    Inbox.update_task(task, %{metadata: metadata}, tenant: tenant_id, actor: actor)
  end

  defp job_args(task, evidence) do
    state = evidence["state"]

    %{
      "schema_version" => @schema_version,
      "tenant_id" => state["tenant_id"],
      "task_id" => task.id,
      "policy_run_id" => state["failed_policy_run"]["id"],
      "canonical_version_id" => state["canonical_version"]["id"],
      "mutation_id" => state["origin"]["mutation_id"],
      "mutation_group_id" => state["origin"]["mutation_group_id"],
      "policy_id" => state["failed_policy_run"]["policy_id"],
      "evidence_digest" => evidence["digest"],
      "actor_user_id" => state["actor"]["user_id"],
      "actor_tenant_user_id" => state["actor"]["tenant_user_id"]
    }
  end

  defp persisted_evidence(task, evidence_digest) do
    case Map.get(task.metadata || %{}, @metadata_key) do
      %{} = evidence ->
        if evidence["digest"] == evidence_digest and valid_evidence?(evidence),
          do: {:ok, evidence},
          else: {:error, :policy_retry_evidence_changed}

      _evidence ->
        {:error, :policy_retry_authority_missing}
    end
  end

  defp validate_job_identity(args, evidence, actor) do
    state = evidence["state"]

    expected = %{
      "schema_version" => @schema_version,
      "tenant_id" => state["tenant_id"],
      "task_id" => get_in(state, ["task", "id"]),
      "policy_run_id" => get_in(state, ["failed_policy_run", "id"]),
      "canonical_version_id" => get_in(state, ["canonical_version", "id"]),
      "mutation_id" => get_in(state, ["origin", "mutation_id"]),
      "mutation_group_id" => get_in(state, ["origin", "mutation_group_id"]),
      "policy_id" => get_in(state, ["failed_policy_run", "policy_id"]),
      "evidence_digest" => evidence["digest"],
      "actor_user_id" => get_in(state, ["actor", "user_id"]),
      "actor_tenant_user_id" => get_in(state, ["actor", "tenant_user_id"])
    }

    valid? =
      args == expected and
        Actor.user_id(actor) == get_in(state, ["actor", "user_id"]) and
        Actor.tenant_user_id(actor) == get_in(state, ["actor", "tenant_user_id"]) and
        Actor.tenant_id(actor) == state["tenant_id"]

    if valid?, do: :ok, else: {:error, :policy_retry_job_identity_changed}
  end

  defp completed_retry(%Task{status: :resolved, resolution_notes: notes}, digest)
       when is_binary(notes) do
    if notes == "policy-failure-retry:v1:#{digest}",
      do: :already_completed,
      else: {:error, :policy_retry_task_terminal}
  end

  defp completed_retry(%Task{status: status}, _digest) when status in [:open, :in_progress],
    do: :continue

  defp completed_retry(_task, _digest), do: {:error, :policy_retry_task_terminal}

  defp successful_retry?(%PolicyRun{status: :completed}), do: :ok
  defp successful_retry?(:already_processed), do: {:error, :policy_retry_unexpected_no_op}
  defp successful_retry?(_result), do: {:error, :policy_retry_not_completed}

  if Application.compile_env(:backfill_core, :environment) == :test do
    defp execute_probe(authority, result) do
      case Process.get(:policy_failure_retry_execute_probe) do
        probe when is_function(probe, 2) -> probe.(authority, result)
        _probe -> :ok
      end
    end
  else
    defp execute_probe(_authority, _result), do: :ok
  end

  defp resolve_task(task, actor, tenant_id, digest) do
    Inbox.resolve_task(
      task,
      %{
        resolved_by_id: Actor.user_id(actor),
        resolution_notes: "policy-failure-retry:v1:#{digest}"
      },
      tenant: tenant_id,
      actor: actor
    )
  end

  defp validate_task(%Task{
         task_type: :policy_failure,
         source_type: "policy_run",
         status: status
       })
       when status in [:open, :in_progress],
       do: :ok

  defp validate_task(_task), do: {:error, :policy_retry_task_changed}

  defp validate_task_run(task, run) do
    metadata = task.metadata || %{}

    valid? =
      task.tenant_id == run.tenant_id and task.source_id == run.id and run.status == :failed and
        metadata["policy_run_id"] == run.id and metadata["policy_id"] == run.policy_id and
        metadata["document_id"] == run.canonical_document_id and
        metadata["version_id"] == run.canonical_document_version_id

    if valid?, do: :ok, else: {:error, :policy_retry_run_changed}
  end

  defp validate_version(run, version) do
    valid? =
      version.latest == true and version.mutation_id not in [nil, ""] and
        version.tenant_id == run.tenant_id and version.id == run.canonical_document_version_id and
        version.document_id == run.canonical_document_id

    if valid?, do: :ok, else: {:error, :policy_retry_version_changed}
  end

  defp validate_mutation(version, mutation) do
    valid? =
      mutation.tenant_id == version.tenant_id and mutation.result_version_id == version.id and
        mutation.document_id == version.document_id and mutation.outcome == :version_created and
        mutation.mutation_group_id not in [nil, ""]

    if valid?, do: :ok, else: {:error, :policy_retry_mutation_changed}
  end

  defp validate_group(mutation, group) do
    if group.tenant_id == mutation.tenant_id and group.id == mutation.mutation_group_id and
         group.status == :committed,
       do: :ok,
       else: {:error, :policy_retry_group_changed}
  end

  defp policy_meta(version, policy_id) do
    document = %{
      document_type: version.document_type,
      tenant_id: version.tenant_id,
      id: version.document_id
    }

    document
    |> Registry.list_applicable_to_document()
    |> Registry.resolve_conflicts(document)
    |> Enum.find(&(&1.id == policy_id))
    |> case do
      nil -> {:error, :policy_retry_policy_changed}
      policy_meta -> {:ok, policy_meta}
    end
  end

  defp task_snapshot(task) do
    metadata = Map.delete(task.metadata || %{}, @metadata_key)

    %{
      "id" => task.id,
      "tenant_id" => task.tenant_id,
      "source_type" => task.source_type,
      "source_id" => task.source_id,
      "title" => task.title,
      "description" => task.description,
      "priority" => Atom.to_string(task.priority),
      "status" => Atom.to_string(task.status),
      "inserted_at" => datetime(task.inserted_at),
      "metadata_digest" => CanonicalJSON.sha256(metadata)
    }
  end

  defp policy_input_digest(version) do
    CanonicalJSON.sha256(%{
      "tenant_id" => version.tenant_id,
      "id" => version.id,
      "document_id" => version.document_id,
      "document_type" => version.document_type,
      "payload_hash" => version.payload_hash,
      "canonical_content_hash" => version.canonical_content_hash,
      "version_sequence" => version.version_sequence,
      "mutation_id" => version.mutation_id
    })
  end

  defp evidence_request(evidence) do
    actor = evidence["state"]["actor"]
    %{request_id: actor["request_id"], session_digest: actor["session_digest"]}
  end

  defp evidence_matches_authority?(evidence, authority, actor) do
    request = evidence_request(evidence)
    expected = build_evidence(authority, actor, request)

    accepted_release =
      get_in(evidence, ["state", "accepted_components", "accepted_release_digest"])

    expected =
      put_in(
        expected,
        ["state", "accepted_components", "accepted_release_digest"],
        accepted_release
      )

    expected =
      Map.put(
        expected,
        "digest",
        CanonicalJSON.sha256(%{"policy_failure_retry" => expected["state"]})
      )

    evidence == expected
  end

  defp retry_transaction(tenant_id, fun) do
    SnapshotTransaction.run(fn ->
      TenantContext.with(tenant_id, fn -> retry_transaction_body(tenant_id, fun) end)
    end)
    |> Repo.unwrap_transaction()
  end

  defp retry_transaction_body(tenant_id, fun) do
    Repo.put_tenant(tenant_id)

    case fun.() do
      {:error, reason} -> Repo.rollback(reason)
      result -> result
    end
  end

  defp lock_task(tenant_id, id),
    do:
      Task
      |> where([row], row.tenant_id == ^tenant_id and row.id == ^id)
      |> lock("FOR UPDATE")
      |> Repo.one()

  defp lock_run(tenant_id, id),
    do:
      PolicyRun
      |> where([row], row.tenant_id == ^tenant_id and row.id == ^id)
      |> lock("FOR UPDATE")
      |> Repo.one()

  defp lock_version(tenant_id, id),
    do:
      CanonicalVersion
      |> where([row], row.tenant_id == ^tenant_id and row.id == ^id)
      |> lock("FOR SHARE")
      |> Repo.one()

  defp lock_mutation(tenant_id, id),
    do:
      CanonicalMutation
      |> where([row], row.tenant_id == ^tenant_id and row.id == ^id)
      |> lock("FOR SHARE")
      |> Repo.one()

  defp lock_group(tenant_id, id),
    do:
      LedgerMutationGroup
      |> where([row], row.tenant_id == ^tenant_id and row.id == ^id)
      |> lock("FOR SHARE")
      |> Repo.one()

  defp lock_manifest(tenant_id, hash),
    do:
      ExecutionManifest
      |> where([row], row.tenant_id == ^tenant_id and row.composite_hash == ^hash)
      |> lock("FOR SHARE")
      |> Repo.one()

  defp lock_tenant(tenant_id),
    do:
      Tenant
      |> where([row], row.id == ^tenant_id)
      |> lock("FOR SHARE")
      |> Repo.one()

  defp reconstruct_actor(tenant_id, user_id, tenant_user_id) do
    with %User{} = user <- Repo.get(User, user_id),
         %Tenant{} = tenant <- lock_tenant(tenant_id),
         %TenantUser{} = tenant_user <-
           TenantUser
           |> where(
             [row],
             row.tenant_id == ^tenant_id and row.id == ^tenant_user_id and row.user_id == ^user_id and
               row.invite_status == :accepted and row.role in [:admin, :accountant, :member]
           )
           |> lock("FOR SHARE")
           |> Repo.one() do
      {:ok, Actor.new(user, tenant, tenant_user)}
    else
      nil -> {:error, :policy_retry_actor_changed}
    end
  end

  defp validate_actor(%Actor{} = actor, tenant_id) do
    valid? =
      Actor.user_id(actor) not in [nil, ""] and Actor.tenant_id(actor) == tenant_id and
        Actor.tenant_user_id(actor) not in [nil, ""] and
        actor.tenant_user.user_id == actor.user.id and
        actor.tenant_user.tenant_id == tenant_id and actor.tenant_user.invite_status == :accepted and
        actor.role in [:admin, :accountant, :member]

    if valid?, do: :ok, else: {:error, :policy_retry_actor_unauthorized}
  end

  defp validate_actor(_actor, _tenant_id), do: {:error, :policy_retry_actor_unauthorized}

  defp validate_request_identity(%{request_id: request_id, session_digest: session_digest})
       when is_binary(request_id) and request_id != "" and is_binary(session_digest) and
              session_digest != "",
       do: :ok

  defp validate_request_identity(_identity), do: {:error, :policy_retry_request_invalid}

  defp datetime(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp datetime(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp datetime(value), do: value
end
