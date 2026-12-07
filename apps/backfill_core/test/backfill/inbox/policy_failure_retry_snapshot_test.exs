# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.PolicyFailureRetrySnapshotTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Accounts.User
  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.{Inbox, Workflow}
  alias Backfill.Inbound.Finance.InvoiceWorkflow
  alias Backfill.Inbox.{PolicyFailureRetry, TaskGenerator}
  alias Backfill.LedgerCI.ExecutionManifests
  alias Backfill.Policies.{Config, Registry}
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    ExecutionManifest,
    LedgerMutationGroup,
    PolicyRun
  }

  alias Backfill.Resources.Finance.{Account, Invoice, JournalEntry}
  alias Backfill.TenantsFixtures
  alias Backfill.Workers.PolicyFailureRetryWorker
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    owner = Sandbox.start_owner!(Repo, sandbox: false, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    Process.delete(:backfill_data_case_sandbox_transaction)
    :ok
  end

  @tag :production_shaped
  test "real retry executes and resolves under a production repeatable-read boundary" do
    context = accepted_retry_fixture!()
    test_pid = self()

    Process.put(:policy_failure_retry_execute_probe, fn authority, result ->
      [[isolation]] = Repo.query!("SHOW transaction_isolation", []).rows
      send(test_pid, {:policy_retry_execute_probe, isolation, authority.run.id, result.status})
      :ok
    end)

    try do
      assert :ok = PolicyFailureRetryWorker.perform(%Oban.Job{args: context.job.args})

      assert_receive {:policy_retry_execute_probe, "repeatable read", failed_run_id, :completed}
      assert failed_run_id == context.failed_run.id

      resolved =
        Inbox.get_task!(context.task.id, tenant: context.tenant.id, actor: context.actor)

      assert resolved.status == :resolved
      assert resolved.resolved_by_id == context.user.id

      Repo.with_tenant(context.tenant.id, fn ->
        refute Repo.get(PolicyRun, context.failed_run.id)
      end)

      assert completed_policy_run_count(context) == 1
      assert journal_entry_count(context) == 1

      assert :ok = PolicyFailureRetryWorker.perform(%Oban.Job{args: context.job.args})
      assert completed_policy_run_count(context) == 1
      assert journal_entry_count(context) == 1
    after
      Process.delete(:policy_failure_retry_execute_probe)
      cleanup_fixture(context)
    end
  end

  @tag :production_shaped
  test "execution failure rolls back the real policy and task boundary without state changes" do
    context = accepted_retry_fixture!()
    before_retry = retry_state(context)
    test_pid = self()

    Process.put(:policy_failure_retry_execute_probe, fn authority, result ->
      [[isolation]] = Repo.query!("SHOW transaction_isolation", []).rows

      send(
        test_pid,
        {:policy_retry_rollback_probe, isolation, authority.run.id, result.status,
         completed_policy_run_count(context), journal_entry_count(context)}
      )

      {:error, :forced_policy_retry_execution_failure}
    end)

    try do
      assert {:error, :forced_policy_retry_execution_failure} =
               PolicyFailureRetryWorker.perform(%Oban.Job{args: context.job.args})

      assert_receive {:policy_retry_rollback_probe, "repeatable read", failed_run_id, :completed,
                      1, 1}

      assert failed_run_id == context.failed_run.id
      assert retry_state(context) == before_retry
    after
      Process.delete(:policy_failure_retry_execute_probe)
      cleanup_fixture(context)
    end
  end

  defp accepted_retry_fixture! do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    actor = Actor.new(user, tenant, tenant_user)

    revenue =
      Repo.with_tenant(tenant.id, fn ->
        Account
        |> where([row], row.tenant_id == ^tenant.id and row.slot == "revenue")
        |> Repo.one!()
      end)

    source_id = "policy-retry-snapshot-#{System.unique_integer([:positive])}"

    payload = %{
      "invoice_id" => source_id,
      "source_id" => source_id,
      "source_system" => "ui",
      "document_number" => "INV-POLICY-RETRY-SNAPSHOT",
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => "2026-07-31",
      "status" => "open",
      "customer" => %{"name" => "Policy Retry Snapshot Customer"},
      "lines" => [
        %{
          "line_key" => "policy-retry-snapshot-line-1",
          "line_type" => "service",
          "description" => "Policy retry snapshot service",
          "amount" => "100.00",
          "account_id" => revenue.id
        }
      ]
    }

    assert {:ok, result} =
             InvoiceWorkflow.process(tenant, payload,
               actor: actor,
               actor_provenance: [
                 surface: :ui,
                 action: :create,
                 idempotency_key: source_id,
                 executor_id: "Backfill.Inbox.PolicyFailureRetrySnapshotTest/create"
               ],
               policy_enqueue_fun: fn version, _tenant_id -> {:ok, version} end,
               reactor_async?: false,
               quarantine?: false
             )

    version =
      Repo.with_tenant(tenant.id, fn ->
        Repo.get!(CanonicalVersion, result.document_version_id)
      end)

    policy_meta =
      version
      |> Registry.list_applicable_to_document()
      |> Registry.resolve_conflicts(version)
      |> Enum.find(&(&1.id == Registry.invoice_to_journal_policy_id()))

    posting_mode = Config.get_posting_mode(policy_meta, tenant, version.document_type)

    assert {:ok, %{manifest: manifest}} =
             ExecutionManifests.capture(version, policy_meta, tenant, posting_mode)

    failed_run =
      Workflow.create_policy_run!(
        %{
          tenant_id: tenant.id,
          policy_id: policy_meta.id,
          canonical_document_version_id: version.id,
          canonical_document_id: version.document_id,
          manifest_hash: manifest.composite_hash,
          posting_mode: posting_mode
        },
        tenant: tenant.id,
        authorize?: false
      )

    assert {:ok, running_run} =
             Workflow.run_policy_run(failed_run, tenant: tenant.id, authorize?: false)

    assert {:ok, failed_run} =
             Workflow.fail_policy_run(
               running_run,
               %{error: %{"message" => "transient policy failure"}},
               tenant: tenant.id,
               authorize?: false
             )

    assert {:ok, task} = TaskGenerator.create_from_policy_run(failed_run, tenant_id: tenant.id)

    assert {:ok, job} =
             PolicyFailureRetry.enqueue(
               tenant,
               task.id,
               actor,
               %{
                 request_id:
                   "policy-retry-snapshot-request-#{System.unique_integer([:positive])}",
                 session_digest: String.duplicate("s", 64)
               }
             )

    %{
      actor: actor,
      failed_run: failed_run,
      job: job,
      task: task,
      tenant: tenant,
      user: user,
      version: version
    }
  end

  defp retry_state(context) do
    tenant_id = context.tenant.id

    Repo.with_tenant(tenant_id, fn ->
      task = Inbox.get_task!(context.task.id, tenant: tenant_id, actor: context.actor)
      version = Repo.get!(CanonicalVersion, context.version.id)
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
        execution_manifests:
          Repo.all(
            from(manifest in ExecutionManifest,
              where: manifest.tenant_id == ^tenant_id,
              order_by: manifest.id,
              select: {manifest.id, manifest.composite_hash, manifest.inserted_at}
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

  defp completed_policy_run_count(context) do
    Repo.with_tenant(context.tenant.id, fn ->
      Repo.aggregate(
        from(run in PolicyRun,
          where:
            run.tenant_id == ^context.tenant.id and
              run.canonical_document_version_id == ^context.version.id and
              run.status == :completed
        ),
        :count
      )
    end)
  end

  defp journal_entry_count(context) do
    Repo.with_tenant(context.tenant.id, fn ->
      Repo.aggregate(
        from(entry in JournalEntry,
          where:
            entry.tenant_id == ^context.tenant.id and
              entry.canonical_document_version_id == ^context.version.id
        ),
        :count
      )
    end)
  end

  defp cleanup_fixture(context) do
    Repo.delete_all(
      from(job in Oban.Job,
        where: fragment("?->>'tenant_id' = ?", job.args, ^context.tenant.id)
      )
    )

    Repo.with_tenant(context.tenant.id, fn ->
      Repo.query!("DELETE FROM tenants WHERE id = $1", [Ecto.UUID.dump!(context.tenant.id)])
    end)

    Repo.delete_all(from(user in User, where: user.id == ^context.user.id))
  end
end
