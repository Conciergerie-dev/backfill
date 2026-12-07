# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.RecurringTemplateSchedulerTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Domains.Finance
  alias Backfill.Provenance.{RecurringInvoiceOccurrence, RecurringVendorBillOccurrence}
  alias Backfill.TenantsFixtures
  alias Backfill.Workers.RecurringTemplateInstantiateWorker
  alias Backfill.Workers.RecurringTemplateScheduler

  test "enqueues only due active recurring templates" do
    now = DateTime.utc_now()
    due_tenant = create_tenant!("due")
    future_tenant = create_tenant!("future")

    due_template =
      create_template!(due_tenant,
        next_run_at: DateTime.add(now, -60, :second)
      )

    future_template =
      create_template!(future_tenant,
        next_run_at: DateTime.add(now, 60, :second)
      )

    due_args = RecurringInvoiceOccurrence.job_args(due_template)

    assert Map.keys(due_args) |> Enum.sort() ==
             ~w(scheduled_at schema_version template_digest template_id tenant_id)

    assert Enum.all?(Map.keys(due_args), &is_binary/1)
    assert due_args["schema_version"] == 1
    assert due_args["scheduled_at"] == DateTime.to_iso8601(due_template.next_run_at)
    assert byte_size(due_args["template_digest"]) == 64

    :ok = RecurringTemplateScheduler.perform(%Oban.Job{args: %{}})

    assert_enqueued(
      worker: RecurringTemplateInstantiateWorker,
      args: due_args
    )

    refute_enqueued(
      worker: RecurringTemplateInstantiateWorker,
      args: RecurringInvoiceOccurrence.job_args(future_template)
    )
  end

  test "VendorBill enqueues one immutable schema-v1 occurrence" do
    tenant = create_tenant!("vendor-bill")

    template =
      create_template!(tenant,
        entity_type: :vendor_bill,
        next_run_at: DateTime.add(DateTime.utc_now(), -60, :second)
      )

    :ok = RecurringTemplateScheduler.perform(%Oban.Job{args: %{}})

    args = RecurringVendorBillOccurrence.job_args(template)

    assert Map.keys(args) |> Enum.sort() ==
             ~w(entity_type scheduled_at schema_version template_digest template_id tenant_id)

    assert args["entity_type"] == "vendor_bill"
    assert args["schema_version"] == 1
    assert args["scheduled_at"] == DateTime.to_iso8601(template.next_run_at)
    assert byte_size(args["template_digest"]) == 64

    assert_enqueued(
      worker: RecurringTemplateInstantiateWorker,
      args: args
    )
  end

  test "one oversized template cannot abort later due-template enqueue" do
    tenant = create_tenant!("oversized")
    now = DateTime.utc_now()

    oversized =
      create_template!(tenant,
        next_run_at: DateTime.add(now, -120, :second),
        payload: %{"metadata" => %{"oversized" => String.duplicate("x", 270_000)}}
      )

    valid =
      create_template!(tenant,
        next_run_at: DateTime.add(now, -60, :second)
      )

    assert :ok = RecurringTemplateScheduler.perform(%Oban.Job{args: %{}})

    refute_enqueued(
      worker: RecurringTemplateInstantiateWorker,
      args: %{"template_id" => oversized.id}
    )

    assert_enqueued(
      worker: RecurringTemplateInstantiateWorker,
      args: RecurringInvoiceOccurrence.job_args(valid)
    )
  end

  defp create_tenant!(slug) do
    TenantsFixtures.tenant_fixture(%{
      name: "Recurring #{slug}",
      slug: "recurring-#{slug}-#{System.unique_integer([:positive])}"
    })
  end

  defp create_template!(tenant, opts) do
    Finance.create_recurring_template!(
      %{
        name: "Monthly Invoice",
        entity_type: Keyword.get(opts, :entity_type, :invoice),
        mode: :scheduled,
        schedule: "0 9 1 * *",
        payload: Keyword.get(opts, :payload, invoice_payload()),
        next_run_at: Keyword.fetch!(opts, :next_run_at)
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp invoice_payload do
    %{
      "currency" => "USD",
      "total_amount" => "120.00",
      "lines" => [
        %{
          "amount" => "120.00",
          "description" => "Monthly service",
          "line_key" => "monthly-service",
          "line_ref" => "monthly-service"
        }
      ]
    }
  end
end
