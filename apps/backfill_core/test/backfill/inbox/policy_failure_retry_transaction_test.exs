# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.PolicyFailureRetryTransactionTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Backfill.Accounts.User
  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Workflow
  alias Backfill.Inbound.Finance.InvoiceWorkflow
  alias Backfill.Inbox.{PolicyFailureRetry, TaskGenerator}
  alias Backfill.LedgerCI.ExecutionManifests
  alias Backfill.Policies.{Config, Registry, Transition}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, PolicyRun, TenantUser}
  alias Backfill.Resources.Finance.{Account, JournalEntry}
  alias Backfill.Resources.Inbox.Task, as: InboxTask
  alias Backfill.TenantsFixtures
  alias Backfill.Workers.PolicyFailureRetryWorker
  alias Ecto.Adapters.SQL.Sandbox

  @moduletag :production_shaped

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    {user, _tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})

    on_exit(fn ->
      :ok = Sandbox.checkout(Repo, sandbox: false)

      try do
        Repo.with_tenant(tenant.id, fn ->
          Repo.delete_all(
            from(job in Oban.Job,
              where: fragment("?->>'tenant_id' = ?", job.args, ^tenant.id)
            )
          )

          Repo.query!("DELETE FROM tenants WHERE id = $1", [Ecto.UUID.dump!(tenant.id)])
        end)

        Repo.delete_all(from(record in User, where: record.id == ^user.id))
      after
        Sandbox.checkin(Repo)
      end
    end)

    %{tenant: tenant, actor: Actor.new(user, tenant, membership)}
  end

  test "a waiting retry opens a fresh snapshot and revalidates its actor before posting",
       context do
    %{version: version, run: run, task: task} = failed_attempt(context)

    assert {:ok, job} =
             PolicyFailureRetry.enqueue(context.tenant, task.id, context.actor, %{
               request_id: Ecto.UUID.generate(),
               session_digest: "policy-retry-transaction-test"
             })

    parent = self()

    worker =
      Transition.with_document_lock(context.tenant.id, version.document_id, fn ->
        worker =
          Task.async(fn ->
            :ok = Sandbox.checkout(Repo, sandbox: false)

            try do
              [[backend_pid]] = Repo.query!("SELECT pg_backend_pid()", []).rows
              send(parent, {:retry_backend, backend_pid})
              PolicyFailureRetryWorker.perform(%Oban.Job{args: job.args})
            after
              Sandbox.checkin(Repo)
            end
          end)

        assert_receive {:retry_backend, backend_pid}, 5_000
        await_document_lock(backend_pid, System.monotonic_time(:millisecond) + 5_000)

        Repo.with_tenant(context.tenant.id, fn ->
          Repo.update_all(
            from(row in TenantUser, where: row.id == ^context.actor.tenant_user.id),
            set: [role: :viewer]
          )
        end)

        worker
      end)

    assert {:error, :policy_retry_actor_changed} = Task.await(worker, 10_000)

    Repo.with_tenant(context.tenant.id, fn ->
      assert Repo.get!(PolicyRun, run.id).status == :failed
      assert Repo.get!(InboxTask, task.id).status == :open

      assert Repo.aggregate(
               from(entry in JournalEntry, where: entry.tenant_id == ^context.tenant.id),
               :count
             ) == 0

      Repo.update_all(
        from(row in TenantUser, where: row.id == ^context.actor.tenant_user.id),
        set: [role: context.actor.role]
      )
    end)

    assert :ok = PolicyFailureRetryWorker.perform(%Oban.Job{args: job.args})
    assert :ok = PolicyFailureRetryWorker.perform(%Oban.Job{args: job.args})

    Repo.with_tenant(context.tenant.id, fn ->
      assert Repo.get!(InboxTask, task.id).status == :resolved
      refute Repo.get(PolicyRun, run.id)

      assert Repo.aggregate(
               from(entry in JournalEntry, where: entry.tenant_id == ^context.tenant.id),
               :count
             ) == 1
    end)
  end

  defp failed_attempt(context) do
    revenue =
      Repo.with_tenant(context.tenant.id, fn ->
        Repo.one!(
          from(account in Account,
            where: account.tenant_id == ^context.tenant.id and account.slot == "revenue"
          )
        )
      end)

    source_id = "retry-transaction-#{Ecto.UUID.generate()}"

    payload = %{
      "invoice_id" => source_id,
      "source_id" => source_id,
      "source_system" => "ui",
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => "2026-07-31",
      "status" => "open",
      "lines" => [
        %{
          "line_key" => "service",
          "line_type" => "service",
          "description" => "Service",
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
                 executor_id: "Backfill.Inbox.PolicyFailureRetryTransactionTest/create"
               ],
               policy_enqueue_fun: fn version, _tenant_id -> {:ok, version} end,
               reactor_async?: false,
               quarantine?: false
             )

    Repo.with_tenant(context.tenant.id, fn ->
      version = Repo.get!(CanonicalVersion, result.document_version_id)

      policy =
        version
        |> Registry.list_applicable_to_document()
        |> Registry.resolve_conflicts(version)
        |> Enum.find(&(&1.id == Registry.invoice_to_journal_policy_id()))

      posting_mode = Config.get_posting_mode(policy, context.tenant, version.document_type)

      assert {:ok, %{manifest: manifest}} =
               ExecutionManifests.capture(version, policy, context.tenant, posting_mode)

      run =
        Workflow.record_policy_failure!(
          %{
            tenant_id: context.tenant.id,
            policy_id: policy.id,
            canonical_document_version_id: version.id,
            canonical_document_id: version.document_id,
            manifest_hash: manifest.composite_hash,
            posting_mode: posting_mode,
            error: %{"message" => "Transient policy failure"}
          },
          tenant: context.tenant.id,
          authorize?: false
        )

      assert {:ok, task} = TaskGenerator.create_from_policy_run(run, tenant_id: context.tenant.id)
      %{version: version, run: run, task: task}
    end)
  end

  defp await_document_lock(backend_pid, deadline) do
    [[waiting?]] =
      Repo.query!(
        "SELECT EXISTS (SELECT 1 FROM pg_locks WHERE pid = $1 AND locktype = 'advisory' AND NOT granted)",
        [backend_pid]
      ).rows

    unless waiting? do
      assert System.monotonic_time(:millisecond) < deadline,
             "retry did not wait for the document lock"

      Process.sleep(10)
      await_document_lock(backend_pid, deadline)
    end
  end
end
