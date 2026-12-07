# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.GenericInvoiceDependencyInventoryTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Domains.{Import, Platform}
  alias Backfill.Provenance.GenericInvoiceDependencyInventory
  alias Backfill.Quarantine
  alias Backfill.Repo
  alias Backfill.TenantsFixtures
  alias Backfill.Workers.ImportWorker

  test "reports blocking generic dependencies separately from readable history" do
    tenant = TenantsFixtures.tenant_fixture()
    other_tenant = TenantsFixtures.tenant_fixture()

    enabled_connection = create_connection!(tenant.id, "generic", true)
    disabled_connection = create_connection!(tenant.id, "generic", false)
    _other_connection = create_connection!(tenant.id, "stripe", true)
    _other_tenant_connection = create_connection!(other_tenant.id, "generic", true)

    pending = create_import_job!(tenant.id, enabled_connection.connection_id, :pending)
    completed = create_import_job!(tenant.id, disabled_connection.connection_id, :completed)
    other_import = create_import_job!(tenant.id, "stripe-connection", :pending, "stripe")

    scheduled_at = DateTime.add(DateTime.utc_now(), 60, :second)
    insert_import_worker!(pending, scheduled_at)

    completed_oban = insert_import_worker!(completed, scheduled_at)
    set_job_state!(completed_oban, "completed")

    insert_import_worker!(other_import, scheduled_at)

    assert {:ok, open_quarantine} =
             Quarantine.create(%{
               workflow: "generic.finance.invoice",
               reason: "historical_generic_failure",
               payload: %{"invoice_id" => "generic-history-open"},
               tenant_id: tenant.id
             })

    assert {:ok, resolved_quarantine} =
             Quarantine.create(%{
               workflow: "generic.finance.invoice",
               reason: "historical_generic_failure",
               payload: %{"invoice_id" => "generic-history-resolved"},
               tenant_id: tenant.id
             })

    assert {:ok, _resolved} =
             Quarantine.resolve!(resolved_quarantine, %{
               resolved_by: "inventory-test",
               resolution: "Historical only"
             })

    assert {:ok, _other_quarantine} =
             Quarantine.create(%{
               workflow: "inbound.invoice",
               reason: "not_generic",
               payload: %{"invoice_id" => "inbound-history"},
               tenant_id: tenant.id
             })

    assert {:ok, report} = GenericInvoiceDependencyInventory.report(tenant.id)

    assert report == %{
             "blocking_total" => 5,
             "historical_total" => 3,
             "rows" => [
               %{
                 "count" => 1,
                 "disposition" => "blocking_configured",
                 "state" => "disabled",
                 "surface" => "tenant_connection"
               },
               %{
                 "count" => 1,
                 "disposition" => "blocking_configured",
                 "state" => "enabled",
                 "surface" => "tenant_connection"
               },
               %{
                 "count" => 1,
                 "disposition" => "blocking_executable",
                 "state" => "pending",
                 "surface" => "import_job"
               },
               %{
                 "count" => 1,
                 "disposition" => "blocking_executable",
                 "state" => "scheduled",
                 "surface" => "oban_import_job"
               },
               %{
                 "count" => 1,
                 "disposition" => "blocking_replay_dependency",
                 "state" => "open",
                 "surface" => "quarantine_record"
               },
               %{
                 "count" => 1,
                 "disposition" => "historical_non_executable",
                 "state" => "completed",
                 "surface" => "import_job"
               },
               %{
                 "count" => 1,
                 "disposition" => "historical_non_executable",
                 "state" => "completed",
                 "surface" => "oban_import_job"
               },
               %{
                 "count" => 1,
                 "disposition" => "historical_readable",
                 "state" => "resolved",
                 "surface" => "quarantine_record"
               }
             ],
             "schema_version" => 1,
             "total" => 8
           }

    encoded = Jason.encode!(report)
    refute encoded =~ tenant.id
    refute encoded =~ other_tenant.id
    refute encoded =~ enabled_connection.id
    refute encoded =~ pending.id
    refute encoded =~ open_quarantine.id
    refute encoded =~ "generic-history-open"
  end

  test "rejects invalid tenant IDs" do
    assert {:error, :invalid_tenant_id} =
             GenericInvoiceDependencyInventory.report("not-a-tenant")
  end

  defp create_connection!(tenant_id, connector, enabled) do
    Platform.create_connection!(
      %{
        connector: connector,
        connection_id: "#{connector}-#{System.unique_integer([:positive])}",
        label: "#{connector} inventory",
        enabled: enabled,
        config: %{}
      },
      tenant: tenant_id,
      authorize?: false
    )
  end

  defp create_import_job!(tenant_id, connection_id, status, connector \\ "generic") do
    Import.create_import_job!(
      %{
        connector: connector,
        connection_id: connection_id,
        stream: "invoices",
        job_type: :manual,
        status: status
      },
      tenant: tenant_id,
      authorize?: false
    )
  end

  defp insert_import_worker!(import_job, scheduled_at) do
    %{import_job_id: import_job.id, tenant_id: import_job.tenant_id}
    |> ImportWorker.new(scheduled_at: scheduled_at)
    |> Oban.insert!()
  end

  defp set_job_state!(job, state) do
    Oban.Job
    |> where([row], row.id == ^job.id)
    |> Repo.update_all(set: [state: state])
  end
end
