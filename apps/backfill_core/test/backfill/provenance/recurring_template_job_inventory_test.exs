# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.RecurringTemplateJobInventoryTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Domains.Finance
  alias Backfill.Repo

  alias Backfill.Provenance.{
    RecurringInvoiceOccurrence,
    RecurringTemplateJobInventory,
    RecurringVendorBillOccurrence
  }

  alias Backfill.TenantsFixtures
  alias Backfill.Workers.RecurringTemplateInstantiateWorker

  test "reports only aggregate identity/resource/state counts" do
    tenant = TenantsFixtures.tenant_fixture()
    other_tenant = TenantsFixtures.tenant_fixture()
    scheduled_at = DateTime.add(DateTime.utc_now(), 60, :second)

    invoice_template = create_template!(tenant.id, :invoice, scheduled_at)
    vendor_bill_template = create_template!(tenant.id, :vendor_bill, scheduled_at)
    orphaned_template = create_template!(tenant.id, :invoice, scheduled_at)

    insert_job!(RecurringInvoiceOccurrence.job_args(invoice_template), scheduled_at)

    orphaned_args = RecurringInvoiceOccurrence.job_args(orphaned_template)

    Finance.destroy_recurring_template!(orphaned_template,
      tenant: tenant.id,
      authorize?: false
    )

    insert_job!(orphaned_args, scheduled_at)

    insert_job!(
      %{"template_id" => invoice_template.id, "tenant_id" => tenant.id},
      scheduled_at
    )

    insert_job!(
      %{"template_id" => vendor_bill_template.id, "tenant_id" => tenant.id},
      scheduled_at
    )

    insert_job!(
      RecurringVendorBillOccurrence.job_args(vendor_bill_template),
      scheduled_at
    )

    insert_job!(
      %{
        "schema_version" => 99,
        "template_id" => invoice_template.id,
        "tenant_id" => tenant.id
      },
      scheduled_at
    )

    insert_job!(
      %{"template_id" => Ecto.UUID.generate(), "tenant_id" => tenant.id},
      scheduled_at
    )

    cancelled_invoice = create_template!(tenant.id, :invoice, scheduled_at)

    cancelled_job =
      insert_job!(
        %{"template_id" => cancelled_invoice.id, "tenant_id" => tenant.id},
        scheduled_at
      )

    set_job_state!(cancelled_job, "cancelled")

    completed_invoice = create_template!(tenant.id, :invoice, scheduled_at)

    completed_job =
      insert_job!(
        %{
          "extra" => "malformed",
          "template_id" => completed_invoice.id,
          "tenant_id" => tenant.id
        },
        scheduled_at
      )

    set_job_state!(completed_job, "completed")

    discarded_vendor_bill = create_template!(tenant.id, :vendor_bill, scheduled_at)

    discarded_job =
      insert_job!(
        RecurringVendorBillOccurrence.job_args(discarded_vendor_bill),
        scheduled_at
      )

    set_job_state!(discarded_job, "discarded")

    other_template = create_template!(other_tenant.id, :invoice, scheduled_at)
    insert_job!(RecurringInvoiceOccurrence.job_args(other_template), scheduled_at)

    assert {:ok, report} = RecurringTemplateJobInventory.report(tenant.id)

    assert report["schema_version"] == 1
    assert report["total"] == 10
    assert report["blocking_total"] == 4
    assert report["dependency_blocked_total"] == 0
    assert report["historical_total"] == 3
    assert report["retained_total"] == 0

    assert report["rows"] == [
             %{
               "count" => 1,
               "disposition" => "authenticated_orphan",
               "identity" => "authenticated_v1_orphan",
               "resource" => "missing",
               "state" => "scheduled"
             },
             %{
               "count" => 1,
               "disposition" => "authenticated_pending",
               "identity" => "authenticated_v1",
               "resource" => "invoice",
               "state" => "scheduled"
             },
             %{
               "count" => 1,
               "disposition" => "authenticated_pending",
               "identity" => "authenticated_vendor_bill_v1",
               "resource" => "vendor_bill",
               "state" => "scheduled"
             },
             %{
               "count" => 1,
               "disposition" => "blocking_invalid",
               "identity" => "malformed",
               "resource" => "invoice",
               "state" => "scheduled"
             },
             %{
               "count" => 1,
               "disposition" => "blocking_orphaned",
               "identity" => "legacy_orphan",
               "resource" => "missing",
               "state" => "scheduled"
             },
             %{
               "count" => 1,
               "disposition" => "blocking_retired_invoice",
               "identity" => "pre_v1_invoice",
               "resource" => "invoice",
               "state" => "scheduled"
             },
             %{
               "count" => 1,
               "disposition" => "blocking_retired_vendor_bill",
               "identity" => "pre_v1_vendor_bill_queued",
               "resource" => "vendor_bill",
               "state" => "scheduled"
             },
             %{
               "count" => 1,
               "disposition" => "historical_non_executable",
               "identity" => "pre_v1_invoice",
               "resource" => "invoice",
               "state" => "cancelled"
             },
             %{
               "count" => 1,
               "disposition" => "historical_non_executable",
               "identity" => "malformed",
               "resource" => "invoice",
               "state" => "completed"
             },
             %{
               "count" => 1,
               "disposition" => "historical_non_executable",
               "identity" => "authenticated_vendor_bill_v1",
               "resource" => "vendor_bill",
               "state" => "discarded"
             }
           ]

    encoded = Jason.encode!(report)
    refute encoded =~ invoice_template.id
    refute encoded =~ vendor_bill_template.id
    refute encoded =~ tenant.id
    refute encoded =~ other_tenant.id
    refute encoded =~ "template_digest"
    refute encoded =~ DateTime.to_iso8601(scheduled_at)
  end

  test "rejects invalid tenant IDs" do
    assert {:error, :invalid_tenant_id} =
             RecurringTemplateJobInventory.report("not-a-tenant")
  end

  defp create_template!(tenant_id, entity_type, scheduled_at) do
    Finance.create_recurring_template!(
      %{
        name: "#{entity_type} #{System.unique_integer([:positive])}",
        entity_type: entity_type,
        mode: :scheduled,
        schedule: "* * * * *",
        payload: %{},
        next_run_at: scheduled_at
      },
      tenant: tenant_id,
      authorize?: false
    )
  end

  defp insert_job!(args, scheduled_at) do
    args
    |> RecurringTemplateInstantiateWorker.new(scheduled_at: scheduled_at)
    |> Oban.insert!()
  end

  defp set_job_state!(job, state) do
    Oban.Job
    |> where([row], row.id == ^job.id)
    |> Repo.update_all(set: [state: state])
  end
end
