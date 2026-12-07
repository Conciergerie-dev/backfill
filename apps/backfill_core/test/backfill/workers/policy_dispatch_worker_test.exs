# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.PolicyDispatchWorkerTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  @repo_root_config Path.expand("../../../../../config/config.exs", __DIR__)
  @worker_source Path.expand("../../../lib/backfill/workers/policy_dispatch_worker.ex", __DIR__)

  import Backfill.TenantsFixtures

  alias Backfill.Inbound.Finance.InvoiceWorkflow
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, PolicyRun, TenantConnection}
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.Workers.{PolicyDispatchWorker, RunPoliciesWorker}

  setup do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)
    %{tenant: tenant, connection: create_connection!(tenant)}
  end

  test "discards legacy repair jobs without canonical or ledger side effects", %{
    tenant: tenant,
    connection: connection
  } do
    {:ok, _result} = create_invoice_version(tenant, connection)

    normal_policy_jobs = length(all_enqueued(worker: RunPoliciesWorker))
    assert normal_policy_jobs > 0

    before_counts = {
      Repo.aggregate(CanonicalVersion, :count, :id),
      Repo.aggregate(PolicyRun, :count, :id),
      Repo.aggregate(JournalEntry, :count, :id)
    }

    job = %Oban.Job{args: %{"tenant_id" => tenant.id}}

    assert {:discard, :unauthenticated_policy_dispatch_retired} =
             PolicyDispatchWorker.perform(job)

    assert {
             Repo.aggregate(CanonicalVersion, :count, :id),
             Repo.aggregate(PolicyRun, :count, :id),
             Repo.aggregate(JournalEntry, :count, :id)
           } == before_counts

    assert length(all_enqueued(worker: RunPoliciesWorker)) == normal_policy_jobs
  end

  test "retired worker contains no policy discovery or execution path" do
    source = File.read!(@worker_source)

    refute source =~ "Backfill.Repo"
    refute source =~ "Engine.run_for_canonical"
    refute source =~ "RunPoliciesWorker.enqueue"
    refute source =~ "CanonicalVersion"
    refute source =~ "PolicyRun"
  end

  test "legacy dispatch worker is not scheduled and old single-run worker is gone" do
    oban_config =
      @repo_root_config
      |> Config.Reader.read!(env: :prod)
      |> Keyword.fetch!(:backfill_core)
      |> Keyword.fetch!(Oban)

    crontab =
      oban_config
      |> Keyword.fetch!(:plugins)
      |> Enum.find_value(fn
        {Oban.Plugins.Cron, opts} -> Keyword.fetch!(opts, :crontab)
        _plugin -> nil
      end)

    refute Enum.any?(crontab, fn
             {_schedule, PolicyDispatchWorker} -> true
             {_schedule, PolicyDispatchWorker, _opts} -> true
             _entry -> false
           end)

    refute Keyword.has_key?(Keyword.fetch!(oban_config, :queues), :policy_execution)
    refute Code.ensure_loaded?(Backfill.Workers.PolicyExecutionWorker)
  end

  defp create_invoice_version(tenant, connection) do
    payload = %{
      "invoice_id" => "inv_#{System.unique_integer([:positive])}",
      "connection_id" => connection.id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "issued_at" => "2026-01-15T12:00:00Z",
      "lines" => []
    }

    InvoiceWorkflow.process(tenant, %{"document_type" => "invoice", "payload" => payload})
  end

  defp create_connection!(tenant) do
    Ash.create!(
      TenantConnection,
      %{
        connector: "test",
        connection_id: "test_#{System.unique_integer([:positive])}",
        label: "Test Connection",
        enabled: true,
        config: %{}
      },
      tenant: tenant.id
    )
  end
end
