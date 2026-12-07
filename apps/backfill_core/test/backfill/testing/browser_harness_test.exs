# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.BrowserHarnessTest do
  use Backfill.DataCase, async: false

  import Ecto.Query
  import Backfill.AccountsFixtures
  import Backfill.TenantsFixtures

  alias Backfill.Accounts.User
  alias Backfill.Domains.Inbox
  alias Backfill.Quarantine
  alias Backfill.Repo
  alias Backfill.Resources.Inbox.Task, as: InboxTask
  alias Backfill.Resources.QuarantineRecord
  alias Backfill.Testing.BrowserHarness

  test "cleanup refuses a non-scenario tenant before deleting its browser user" do
    tenant = tenant_fixture(%{slug: "ordinary-company-#{System.unique_integer([:positive])}"})

    user =
      user_fixture(%{
        tenant: tenant,
        email: "browser-#{Ecto.UUID.generate()}@example.test"
      })

    assert {:ok, job} =
             %{tenant_id: tenant.id}
             |> Oban.Job.new(
               worker: "Backfill.Workers.RunPoliciesWorker",
               queue: :policy_dispatch
             )
             |> Oban.insert()

    assert {:error, :unsafe_browser_cleanup_target} = BrowserHarness.cleanup(tenant.id, user.id)
    assert Repo.get(User, user.id)
    assert Repo.get(Oban.Job, job.id)
    assert {:ok, _tenant} = Backfill.Tenants.get_tenant(tenant.id)
  end

  test "cleanup refuses a real user even for a scenario-shaped tenant" do
    tenant =
      tenant_fixture(%{slug: "scenario-browser-#{System.unique_integer([:positive])}"})

    user = user_fixture(%{tenant: tenant, email: "developer@example.com"})

    assert {:error, :unsafe_browser_cleanup_target} = BrowserHarness.cleanup(tenant.id, user.id)
    assert Repo.get(User, user.id)
    assert {:ok, _tenant} = Backfill.Tenants.get_tenant(tenant.id)
  end

  test "cleanup removes a validated browser user and scenario tenant" do
    tenant =
      tenant_fixture(%{slug: "scenario-browser-#{System.unique_integer([:positive])}"})

    user =
      user_fixture(%{
        tenant: tenant,
        email: "browser-#{Ecto.UUID.generate()}@example.test"
      })

    assert :ok = BrowserHarness.cleanup(tenant.id, user.id)
    refute Repo.get(User, user.id)
    assert {:error, _reason} = Backfill.Tenants.get_tenant(tenant.id)
  end

  test "authenticates exact retained quarantine and rejects missing or changed authority" do
    tenant = scenario_tenant()
    {record, task} = quarantine_authority(tenant, "inbound.invoice")

    manifest =
      %{"tenantId" => tenant.id}
      |> Map.merge(BrowserHarness.retained_quarantine_authority(record, task))

    assert :ok = BrowserHarness.authenticate_retained_quarantine(manifest)

    missing =
      manifest
      |> Map.put("quarantineRecordId", Ecto.UUID.generate())

    assert {:error, :browser_quarantine_record_missing} =
             BrowserHarness.authenticate_retained_quarantine(missing)

    tampered = put_in(manifest, ["quarantineRecord", "payload"], %{"substituted" => true})

    assert {:error, :browser_quarantine_record_changed} =
             BrowserHarness.authenticate_retained_quarantine(tampered)

    assert {:ok, _resolved} =
             Quarantine.resolve!(record, %{
               resolved_by: "browser-test",
               resolution: "resolved before verification"
             })

    assert {:error, :browser_quarantine_record_changed} =
             BrowserHarness.authenticate_retained_quarantine(manifest)
  end

  test "rejects an inbox task linked to a different quarantine record" do
    tenant = scenario_tenant()
    {record, _task} = quarantine_authority(tenant, "inbound.invoice")
    {_other_record, other_task} = quarantine_authority(tenant, "inbound.customer")

    manifest =
      %{"tenantId" => tenant.id}
      |> Map.merge(BrowserHarness.retained_quarantine_authority(record, other_task))

    assert {:error, :browser_quarantine_task_link_changed} =
             BrowserHarness.authenticate_retained_quarantine(manifest)
  end

  test "rejects open quarantine lifecycle tampering in the persisted row" do
    tenant = scenario_tenant()
    {record, task} = quarantine_authority(tenant, "inbound.invoice")

    manifest =
      %{"tenantId" => tenant.id}
      |> Map.merge(BrowserHarness.retained_quarantine_authority(record, task))

    tampered_at = DateTime.add(DateTime.utc_now(), 60, :second)

    Repo.with_tenant(tenant.id, fn ->
      assert {1, nil} =
               Repo.update_all(
                 from(row in QuarantineRecord, where: row.id == ^record.id),
                 set: [
                   resolution: "mutated without resolving",
                   resolved_at: tampered_at,
                   resolved_by: "unexpected-actor",
                   updated_at: tampered_at
                 ]
               )

      assert %QuarantineRecord{status: :open} = Repo.get!(QuarantineRecord, record.id)
    end)

    assert {:error, :browser_quarantine_record_changed} =
             BrowserHarness.authenticate_retained_quarantine(manifest)
  end

  test "rejects open inbox task lifecycle tampering in the persisted row" do
    tenant = scenario_tenant()
    resolver = user_fixture(%{tenant: tenant})
    {record, task} = quarantine_authority(tenant, "inbound.invoice")

    manifest =
      %{"tenantId" => tenant.id}
      |> Map.merge(BrowserHarness.retained_quarantine_authority(record, task))

    tampered_at = DateTime.add(DateTime.utc_now(), 60, :second)

    Repo.with_tenant(tenant.id, fn ->
      assert {1, nil} =
               Repo.update_all(
                 from(row in InboxTask, where: row.id == ^task.id),
                 set: [
                   resolution_type: :completed,
                   resolved_at: tampered_at,
                   resolved_by_id: resolver.id,
                   resolution_notes: "mutated without resolving",
                   snoozed_until: tampered_at,
                   updated_at: tampered_at
                 ]
               )

      assert %InboxTask{status: :open} = Repo.get!(InboxTask, task.id)
    end)

    assert {:error, :browser_quarantine_task_changed} =
             BrowserHarness.authenticate_retained_quarantine(manifest)
  end

  defp scenario_tenant do
    tenant_fixture(%{slug: "scenario-browser-#{System.unique_integer([:positive])}"})
  end

  defp quarantine_authority(tenant, workflow) do
    assert {:ok, record} =
             Quarantine.create(%{
               workflow: workflow,
               reason: "invalid_payload",
               tenant_id: tenant.id,
               payload: %{"document_type" => String.replace_prefix(workflow, "inbound.", "")},
               details: %{"errors" => %{"source_id" => ["can't be blank"]}}
             })

    assert {:ok, task} =
             Inbox.get_task_for_source("quarantine_record", record.id,
               tenant: tenant.id,
               authorize?: false
             )

    {record, task}
  end
end
