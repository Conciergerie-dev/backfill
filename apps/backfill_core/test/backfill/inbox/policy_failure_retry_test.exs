# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.PolicyFailureRetryTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  @moduletag sandbox_isolation: "REPEATABLE READ"

  import Ecto.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.{Inbox, Workflow}
  alias Backfill.Inbound.Finance.InvoiceWorkflow
  alias Backfill.Inbox.{PolicyFailureRetry, TaskGenerator}
  alias Backfill.LedgerCI.{CanonicalJSON, ExecutionManifests}
  alias Backfill.Policies.{Config, Registry}
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    LedgerMutationGroup,
    PolicyRun,
    Tenant,
    TenantUser
  }

  alias Backfill.Resources.Finance.{Account, Invoice, JournalEntry}
  alias Backfill.TenantsFixtures
  alias Backfill.Workers.PolicyFailureRetryWorker

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    actor = Actor.new(user, tenant, tenant_user)
    previous_release_digest = System.get_env("BACKFILL_RELEASE_DIGEST")

    on_exit(fn ->
      if previous_release_digest do
        System.put_env("BACKFILL_RELEASE_DIGEST", previous_release_digest)
      else
        System.delete_env("BACKFILL_RELEASE_DIGEST")
      end
    end)

    %{actor: actor, tenant: tenant, user: user}
  end

  test "accepted retry survives a rolling release and is exactly once", context do
    System.put_env("BACKFILL_RELEASE_DIGEST", "sha256:policy-retry-accepted")
    fixture = failed_retry_fixture!(context)
    request = request_identity("policy-retry-request-1")

    assert {:ok, first_job} =
             PolicyFailureRetry.enqueue(
               context.tenant,
               fixture.task.id,
               context.actor,
               request
             )

    assert {:ok, duplicate_job} =
             PolicyFailureRetry.enqueue(
               context.tenant,
               fixture.task.id,
               context.actor,
               request
             )

    assert duplicate_job.id == first_job.id
    assert first_job.args["policy_run_id"] == fixture.failed_run.id
    assert first_job.args["canonical_version_id"] == fixture.version.id
    assert first_job.args["mutation_id"] == fixture.version.mutation_id
    assert is_binary(first_job.args["mutation_group_id"])

    accepted_task =
      Inbox.get_task!(fixture.task.id, tenant: context.tenant.id, actor: context.actor)

    evidence = accepted_task.metadata["policy_failure_retry_evidence"]
    assert PolicyFailureRetry.valid_evidence?(evidence)
    assert evidence["state"]["actor"]["user_id"] == context.user.id
    assert evidence["state"]["failed_policy_run"]["id"] == fixture.failed_run.id
    assert evidence["state"]["canonical_version"]["id"] == fixture.version.id
    assert evidence["state"]["origin"]["mutation_id"] == fixture.version.mutation_id
    assert evidence["state"]["origin"]["mutation_group_id"] == first_job.args["mutation_group_id"]
    assert evidence["state"]["worker"]["module"] == inspect(PolicyFailureRetryWorker)

    accepted_components = evidence["state"]["accepted_components"]

    assert accepted_components["release_stripped_code_component"] ==
             Map.delete(fixture.current_components.code_component, "release_digest")

    assert accepted_components["release_stripped_code_hash"] ==
             CanonicalJSON.sha256(accepted_components["release_stripped_code_component"])

    System.put_env("BACKFILL_RELEASE_DIGEST", "sha256:policy-retry-worker-release")

    assert {:ok, rolling_job} =
             PolicyFailureRetry.enqueue(
               context.tenant,
               fixture.task.id,
               context.actor,
               request
             )

    assert rolling_job.id == first_job.id

    assert :ok = PolicyFailureRetryWorker.perform(%Oban.Job{args: first_job.args})
    assert :ok = PolicyFailureRetryWorker.perform(%Oban.Job{args: first_job.args})

    resolved = Inbox.get_task!(fixture.task.id, tenant: context.tenant.id, actor: context.actor)
    assert resolved.status == :resolved
    assert resolved.resolved_by_id == context.user.id
    assert resolved.resolution_notes == "policy-failure-retry:v1:#{evidence["digest"]}"

    Repo.with_tenant(context.tenant.id, fn ->
      assert Repo.aggregate(
               from(run in PolicyRun,
                 where:
                   run.tenant_id == ^context.tenant.id and
                     run.canonical_document_version_id == ^fixture.version.id and
                     run.policy_id == ^fixture.policy_meta.id and run.status == :completed
               ),
               :count
             ) == 1

      assert Repo.aggregate(
               from(entry in JournalEntry,
                 where:
                   entry.tenant_id == ^context.tenant.id and
                     entry.canonical_document_version_id == ^fixture.version.id
               ),
               :count
             ) == 1

      refute Repo.get(PolicyRun, fixture.failed_run.id)

      completed_run =
        Repo.one!(
          from(run in PolicyRun,
            where:
              run.tenant_id == ^context.tenant.id and
                run.canonical_document_version_id == ^fixture.version.id
          )
        )

      refute completed_run.manifest_hash == fixture.failed_run.manifest_hash
    end)
  end

  test "task, config, actor, and job identity drift fail closed without effects", context do
    fixture = failed_retry_fixture!(context)
    request = request_identity("policy-retry-tamper")

    other_tenant = TenantsFixtures.tenant_fixture()

    {other_user, _tenant, other_tenant_user} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: other_tenant})

    assert {:error, :policy_retry_actor_unauthorized} =
             PolicyFailureRetry.enqueue(
               context.tenant,
               fixture.task.id,
               Actor.new(other_user, other_tenant, other_tenant_user),
               request
             )

    assert {:ok, job} =
             PolicyFailureRetry.enqueue(
               context.tenant,
               fixture.task.id,
               context.actor,
               request
             )

    assert {:error, :policy_retry_job_identity_invalid} =
             PolicyFailureRetry.execute(%{tenant_id: context.tenant.id, task_id: fixture.task.id})

    Repo.with_tenant(context.tenant.id, fn ->
      account =
        Account
        |> where([row], row.tenant_id == ^context.tenant.id and row.slot == "revenue")
        |> Repo.one!()

      assert {1, _} =
               Repo.update_all(from(row in Account, where: row.id == ^account.id),
                 set: [active: false]
               )
    end)

    assert_retry_fails_closed(context, fixture, job)
  end

  test "resolved retries reject every redirected persisted job identity without effects",
       context do
    fixture = failed_retry_fixture!(context)
    job = enqueue_retry!(context, fixture, "policy-retry-resolved-identity")

    assert :ok = PolicyFailureRetryWorker.perform(%Oban.Job{args: job.args})

    {other_user, _tenant, other_tenant_user} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: context.tenant})

    before_replays = retry_state(context, fixture)

    redirected_args = [
      {"schema version", Map.put(job.args, "schema_version", 2)},
      {"tenant", Map.put(job.args, "tenant_id", Ecto.UUID.generate())},
      {"task", Map.put(job.args, "task_id", Ecto.UUID.generate())},
      {"policy run", Map.put(job.args, "policy_run_id", Ecto.UUID.generate())},
      {"canonical version", Map.put(job.args, "canonical_version_id", Ecto.UUID.generate())},
      {"mutation", Map.put(job.args, "mutation_id", Ecto.UUID.generate())},
      {"mutation group", Map.put(job.args, "mutation_group_id", Ecto.UUID.generate())},
      {"policy", Map.put(job.args, "policy_id", "redirected-policy")},
      {"evidence", Map.put(job.args, "evidence_digest", String.duplicate("0", 64))},
      {"unexpected field", Map.put(job.args, "redirect", "not-part-of-the-worker-schema")},
      {"actor user", Map.put(job.args, "actor_user_id", Ecto.UUID.generate())},
      {"actor membership", Map.put(job.args, "actor_tenant_user_id", Ecto.UUID.generate())},
      {"other valid actor",
       Map.merge(job.args, %{
         "actor_user_id" => other_user.id,
         "actor_tenant_user_id" => other_tenant_user.id
       })}
    ]

    for {label, args} <- redirected_args do
      assert {:error, _reason} = PolicyFailureRetry.execute(args), label
      assert retry_state(context, fixture) == before_replays, label
    end
  end

  test "accepted dependency identity tampering fails closed without state changes", context do
    fixture = failed_retry_fixture!(context)
    job = enqueue_retry!(context, fixture, "policy-retry-dependency-tamper")

    job =
      rewrite_accepted_components!(context, fixture, job, fn components ->
        code_component = components["release_stripped_code_component"]
        tampered = Map.put(code_component, "extensions", [%{"id" => Ecto.UUID.generate()}])

        components
        |> Map.put("release_stripped_code_component", tampered)
        |> Map.put("release_stripped_code_hash", CanonicalJSON.sha256(tampered))
      end)

    assert_retry_fails_closed(context, fixture, job)
  end

  test "tenant clock drift fails closed without state changes", context do
    fixture = failed_retry_fixture!(context)
    job = enqueue_retry!(context, fixture, "policy-retry-clock")

    changed_timezone =
      if context.tenant.timezone == "Asia/Tokyo", do: "Etc/UTC", else: "Asia/Tokyo"

    Repo.with_tenant(context.tenant.id, fn ->
      assert {1, _} =
               Repo.update_all(
                 from(row in Tenant, where: row.id == ^context.tenant.id),
                 set: [timezone: changed_timezone]
               )
    end)

    assert_retry_fails_closed(context, fixture, job)
  end

  test "policy module and code-component evidence drift fail closed", context do
    fixture = failed_retry_fixture!(context)
    job = enqueue_retry!(context, fixture, "policy-retry-code-component")

    job =
      rewrite_accepted_components!(context, fixture, job, fn components ->
        code_component =
          put_in(
            components,
            ["release_stripped_code_component", "policy_module"],
            %{"name" => "Backfill.Policies.Redirected", "digest" => String.duplicate("a", 64)}
          )["release_stripped_code_component"]

        components
        |> Map.put("policy_module", code_component["policy_module"])
        |> Map.put("release_stripped_code_component", code_component)
        |> Map.put(
          "release_stripped_code_hash",
          CanonicalJSON.sha256(code_component)
        )
      end)

    assert_retry_fails_closed(context, fixture, job)
  end

  test "task metadata cannot redirect a retry to another canonical version", context do
    fixture = failed_retry_fixture!(context)

    assert {:ok, job} =
             PolicyFailureRetry.enqueue(
               context.tenant,
               fixture.task.id,
               context.actor,
               request_identity("policy-retry-redirect")
             )

    task = Inbox.get_task!(fixture.task.id, tenant: context.tenant.id, actor: context.actor)

    assert {:ok, _task} =
             Inbox.update_task(
               task,
               %{metadata: Map.put(task.metadata, "version_id", Ecto.UUID.generate())},
               tenant: context.tenant.id,
               actor: context.actor
             )

    assert {:error, :policy_retry_run_changed} =
             PolicyFailureRetryWorker.perform(%Oban.Job{args: job.args})

    Repo.with_tenant(context.tenant.id, fn ->
      assert Repo.get!(PolicyRun, fixture.failed_run.id).status == :failed

      refute Repo.exists?(
               from(entry in JournalEntry,
                 where:
                   entry.tenant_id == ^context.tenant.id and
                     entry.canonical_document_version_id == ^fixture.version.id
               )
             )
    end)
  end

  test "stale LiveView membership cannot accept retry state", context do
    fixture = failed_retry_fixture!(context)

    Repo.with_tenant(context.tenant.id, fn ->
      assert {1, _} =
               Repo.update_all(
                 from(row in TenantUser, where: row.id == ^context.actor.tenant_user.id),
                 set: [role: :viewer]
               )
    end)

    assert {:error, :policy_retry_actor_changed} =
             PolicyFailureRetry.enqueue(
               context.tenant,
               fixture.task.id,
               context.actor,
               request_identity("policy-retry-stale-membership")
             )

    task = Inbox.get_task!(fixture.task.id, tenant: context.tenant.id)
    refute Map.has_key?(task.metadata, "policy_failure_retry_evidence")

    Repo.with_tenant(context.tenant.id, fn ->
      assert Repo.get!(PolicyRun, fixture.failed_run.id).status == :failed
    end)
  end

  defp failed_retry_fixture!(context) do
    revenue =
      Repo.with_tenant(context.tenant.id, fn ->
        Account
        |> where([row], row.tenant_id == ^context.tenant.id and row.slot == "revenue")
        |> Repo.one!()
      end)

    source_id = "policy-retry-invoice-#{System.unique_integer([:positive])}"

    payload = %{
      "invoice_id" => source_id,
      "source_id" => source_id,
      "source_system" => "ui",
      "document_number" => "INV-POLICY-RETRY",
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => "2026-07-31",
      "status" => "open",
      "customer" => %{"name" => "Policy Retry Customer"},
      "lines" => [
        %{
          "line_key" => "policy-retry-line-1",
          "line_type" => "service",
          "description" => "Policy retry service",
          "amount" => "100.00",
          "account_id" => revenue.id
        }
      ]
    }

    assert {:ok, result} =
             InvoiceWorkflow.process(context.tenant, payload,
               actor: context.actor,
               actor_provenance: [
                 surface: :ui,
                 action: :create,
                 idempotency_key: source_id,
                 executor_id: "Backfill.Inbox.PolicyFailureRetryTest/create"
               ],
               policy_enqueue_fun: fn version, _tenant_id -> {:ok, version} end,
               reactor_async?: false,
               quarantine?: false
             )

    version =
      Repo.with_tenant(context.tenant.id, fn ->
        Repo.get!(CanonicalVersion, result.document_version_id)
      end)

    policy_meta =
      version
      |> Registry.list_applicable_to_document()
      |> Registry.resolve_conflicts(version)
      |> Enum.find(&(&1.id == Registry.invoice_to_journal_policy_id()))

    posting_mode = Config.get_posting_mode(policy_meta, context.tenant, version.document_type)
    resolved = ExecutionManifests.resolve(version, policy_meta, context.tenant, posting_mode)

    assert {:ok, %{manifest: manifest}} =
             ExecutionManifests.capture_resolved(
               context.tenant,
               resolved.components,
               resolved.execution_config
             )

    failed_run =
      Workflow.create_policy_run!(
        %{
          tenant_id: context.tenant.id,
          policy_id: policy_meta.id,
          canonical_document_version_id: version.id,
          canonical_document_id: version.document_id,
          manifest_hash: manifest.composite_hash,
          posting_mode: posting_mode
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, running_run} =
             Workflow.run_policy_run(failed_run,
               tenant: context.tenant.id,
               authorize?: false
             )

    assert {:ok, failed_run} =
             Workflow.fail_policy_run(
               running_run,
               %{error: %{"message" => "transient policy failure"}},
               tenant: context.tenant.id,
               authorize?: false
             )

    assert {:ok, task} =
             TaskGenerator.create_from_policy_run(failed_run, tenant_id: context.tenant.id)

    %{
      current_components: resolved.components,
      failed_run: failed_run,
      policy_meta: policy_meta,
      task: task,
      version: version
    }
  end

  defp enqueue_retry!(context, fixture, request_id) do
    assert {:ok, job} =
             PolicyFailureRetry.enqueue(
               context.tenant,
               fixture.task.id,
               context.actor,
               request_identity(request_id)
             )

    job
  end

  defp rewrite_accepted_components!(context, fixture, job, rewrite) do
    task = Inbox.get_task!(fixture.task.id, tenant: context.tenant.id, actor: context.actor)
    evidence = task.metadata["policy_failure_retry_evidence"]
    state = evidence["state"]
    components = rewrite.(state["accepted_components"])
    state = Map.put(state, "accepted_components", components)

    evidence =
      evidence
      |> Map.put("state", state)
      |> Map.put(
        "digest",
        CanonicalJSON.sha256(%{"policy_failure_retry" => state})
      )

    assert {:ok, _task} =
             Inbox.update_task(
               task,
               %{metadata: Map.put(task.metadata, "policy_failure_retry_evidence", evidence)},
               tenant: context.tenant.id,
               actor: context.actor
             )

    %{job | args: Map.put(job.args, "evidence_digest", evidence["digest"])}
  end

  defp assert_retry_fails_closed(context, fixture, job) do
    before_retry = retry_state(context, fixture)

    assert {:error, :policy_retry_evidence_changed} =
             PolicyFailureRetryWorker.perform(%Oban.Job{args: job.args})

    assert retry_state(context, fixture) == before_retry
  end

  defp retry_state(context, fixture) do
    tenant_id = context.tenant.id

    Repo.with_tenant(tenant_id, fn ->
      task = Inbox.get_task!(fixture.task.id, tenant: tenant_id, actor: context.actor)
      version = Repo.get!(CanonicalVersion, fixture.version.id)
      mutation = Repo.get!(CanonicalMutation, version.mutation_id)
      group = Repo.get!(LedgerMutationGroup, mutation.mutation_group_id)
      invoice = Repo.get!(Invoice, version.document_id)

      %{
        task: Map.take(task, [:id, :status, :resolved_by_id, :resolution_notes, :metadata]),
        invoice: Map.take(invoice, [:id, :source_id, :status, :total_amount, :updated_at]),
        version:
          Map.take(version, [
            :id,
            :document_id,
            :latest,
            :payload_hash,
            :canonical_content_hash,
            :mutation_id,
            :updated_at
          ]),
        mutation:
          Map.take(mutation, [
            :id,
            :outcome,
            :result_version_id,
            :mutation_digest,
            :mutation_group_id
          ]),
        group: Map.take(group, [:id, :status, :origin_digest, :request_digest, :executor_digest]),
        policy_runs:
          Repo.all(
            from(run in PolicyRun,
              where: run.tenant_id == ^tenant_id,
              order_by: run.id,
              select: {run.id, run.status, run.manifest_hash, run.updated_at}
            )
          ),
        journal_entries:
          Repo.all(
            from(entry in JournalEntry,
              where: entry.tenant_id == ^tenant_id,
              order_by: entry.id,
              select: {entry.id, entry.status, entry.policy_id, entry.updated_at}
            )
          ),
        policy_jobs:
          Repo.all(
            from(job in Oban.Job,
              where: fragment("?->>'tenant_id' = ?", job.args, ^tenant_id),
              order_by: job.id,
              select: {job.id, job.state, job.args}
            )
          )
      }
    end)
  end

  defp request_identity(request_id) do
    %{request_id: request_id, session_digest: String.duplicate("d", 64)}
  end
end
