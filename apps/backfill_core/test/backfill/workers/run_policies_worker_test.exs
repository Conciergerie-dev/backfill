# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.RunPoliciesWorkerTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  @moduletag sandbox_isolation: "REPEATABLE READ"

  import Backfill.TenantsFixtures
  alias Ash
  alias Backfill.Inbound.Finance.InvoiceWorkflow
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, TenantConnection}
  alias Backfill.Workers.RunPoliciesWorker
  alias Ecto.Adapters.SQL

  setup do
    tenant = tenant_fixture(%{with_default_chart: true})
    %{tenant: tenant, connection: create_connection!(tenant)}
  end

  test "perform/1 executes successfully", %{tenant: tenant, connection: connection} do
    # 1. Create a document version via workflow
    payload = %{
      "invoice_id" => "inv_#{System.unique_integer()}",
      "connection_id" => connection.id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "issued_at" => "2026-01-15T12:00:00Z",
      "lines" => []
    }

    params = %{"document_type" => "invoice", "payload" => payload}
    {:ok, result} = InvoiceWorkflow.process(tenant, params)

    # 2. Run the worker directly
    version =
      Repo.with_tenant(tenant.id, fn ->
        Repo.get!(CanonicalVersion, result.document_version_id)
      end)

    args = %{"version_id" => version.id, "tenant_id" => tenant.id}

    job = %Oban.Job{args: args}

    assert :ok = RunPoliciesWorker.perform(job)
  end

  test "perform/1 sets RLS context during execution", %{tenant: tenant, connection: connection} do
    # 1. Create a document version via workflow
    payload = %{
      "invoice_id" => "inv_#{System.unique_integer()}",
      "connection_id" => connection.id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "issued_at" => "2026-01-15T12:00:00Z",
      "lines" => []
    }

    params = %{"document_type" => "invoice", "payload" => payload}
    {:ok, result} = InvoiceWorkflow.process(tenant, params)

    version =
      Repo.with_tenant(tenant.id, fn ->
        Repo.get!(CanonicalVersion, result.document_version_id)
      end)

    # 2. Clear any existing tenant context to verify worker sets it
    Repo.clear_tenant()

    # 3. Run the worker
    args = %{"version_id" => version.id, "tenant_id" => tenant.id}

    job = %Oban.Job{args: args}

    assert :ok = RunPoliciesWorker.perform(job)

    # 4. Verify RLS context was set during execution
    %Postgrex.Result{rows: [[value]]} =
      SQL.query!(Repo, "SELECT current_setting('app.current_tenant', true)", [])

    assert value == tenant.id
  end

  test "perform/1 raises when tenant_id is missing from job args" do
    args = %{"version_id" => Ecto.UUID.generate()}
    job = %Oban.Job{args: args}

    assert_raise RuntimeError, ~r/Missing required 'tenant_id'/, fn ->
      RunPoliciesWorker.perform(job)
    end
  end

  test "enqueue is exactly once for one version occurrence", %{
    tenant: tenant,
    connection: connection
  } do
    payload = %{
      "invoice_id" => "inv_#{System.unique_integer()}",
      "connection_id" => connection.id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "issued_at" => "2026-01-15T12:00:00Z",
      "lines" => []
    }

    assert {:ok, result} =
             InvoiceWorkflow.process(tenant, %{"document_type" => "invoice", "payload" => payload})

    version =
      Repo.with_tenant(tenant.id, fn ->
        Repo.get!(CanonicalVersion, result.document_version_id)
      end)

    assert {:ok, first} = RunPoliciesWorker.enqueue(version, tenant.id)
    assert {:ok, second} = RunPoliciesWorker.enqueue(version, tenant.id)
    assert first.id == second.id

    jobs =
      all_enqueued(worker: RunPoliciesWorker)
      |> Enum.filter(&(&1.args["version_id"] == version.id))

    assert length(jobs) == 1
    refute Map.has_key?(hd(jobs).args, "mutation_id")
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
