# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.RecurringTemplateConcurrencyTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Ash
  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Provenance.{RecurringInvoiceOccurrence, RecurringVendorBillOccurrence}
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.{Invoice, JournalEntry, RecurringTemplate, VendorBill}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.{RecurringTemplateInstantiateWorker, RunPoliciesWorker}
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.mode(Repo, :auto)
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

    on_exit(fn ->
      :ok = Sandbox.mode(Repo, :auto)
      TenantsFixtures.delete_committed_tenant!(tenant.id)
      :ok = Sandbox.mode(Repo, :manual)
    end)

    %{tenant: tenant}
  end

  test "two jobs for one scheduled occurrence serialize to one Invoice and one advance", %{
    tenant: tenant
  } do
    scheduled_at = DateTime.add(DateTime.utc_now(), -60, :second)

    revenue_account_id =
      Ledger.list_canonical_accounts!(tenant: tenant.id, authorize?: false)
      |> Enum.find(&(&1.slot == "revenue"))
      |> Map.fetch!(:id)

    template =
      Finance.create_recurring_template!(
        %{
          name: "Concurrent Invoice #{System.unique_integer([:positive])}",
          entity_type: :invoice,
          mode: :scheduled,
          schedule: "* * * * *",
          payload: %{
            "currency" => "USD",
            "total_amount" => "120.00",
            "lines" => [
              %{
                "amount" => "120.00",
                "account_id" => revenue_account_id,
                "description" => "Monthly service",
                "line_key" => "monthly-service",
                "line_ref" => "monthly-service"
              }
            ]
          },
          next_run_at: scheduled_at
        },
        tenant: tenant.id,
        authorize?: false
      )

    args = RecurringInvoiceOccurrence.job_args(template)

    job = %Oban.Job{args: args, attempt: 1, max_attempts: 5}
    parent = self()

    concurrent =
      Task.async(fn ->
        send(parent, :recurring_worker_ready)

        receive do
          :run_recurring_worker -> RecurringTemplateInstantiateWorker.perform(job)
        end
      end)

    assert_receive :recurring_worker_ready
    send(concurrent.pid, :run_recurring_worker)

    assert :ok = RecurringTemplateInstantiateWorker.perform(job)
    assert :ok = Task.await(concurrent, 30_000)

    invoices =
      Invoice
      |> Ash.read!(tenant: tenant.id, authorize?: false)
      |> Enum.filter(&(Map.get(&1.metadata || %{}, "recurring_template_id") == template.id))

    assert length(invoices) == 1
    invoice = hd(invoices)

    assert tenant_document_count(CanonicalMutation, tenant.id, invoice.id) == 1
    assert tenant_document_count(CanonicalVersion, tenant.id, invoice.id) == 1
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 1

    advanced =
      RecurringTemplate
      |> Ash.get!(template.id, tenant: tenant.id, authorize?: false)

    assert advanced.occurrence_count == 1

    [policy_job] =
      all_enqueued(worker: RunPoliciesWorker)
      |> Enum.filter(&(&1.args["tenant_id"] == tenant.id))

    assert :ok = perform_job(RunPoliciesWorker, policy_job.args)
    assert :ok = perform_job(RunPoliciesWorker, policy_job.args)

    assert JournalEntry
           |> Ash.read!(tenant: tenant.id, authorize?: false)
           |> length() == 1
  end

  test "two jobs for one scheduled occurrence serialize to one VendorBill and one advance", %{
    tenant: tenant
  } do
    scheduled_at = DateTime.add(DateTime.utc_now(), -60, :second)

    expense_account_id =
      Ledger.list_canonical_accounts!(tenant: tenant.id, authorize?: false)
      |> Enum.find(&(&1.slot == "expense"))
      |> Map.fetch!(:id)

    vendor =
      Ledger.create_canonical_vendor!(
        %{
          tenant_id: tenant.id,
          source_system: "fixture",
          source_id: "concurrent-recurring-vendor",
          name: "Concurrent Recurring Vendor",
          currency: "USD"
        },
        tenant: tenant.id
      )

    template =
      Finance.create_recurring_template!(
        %{
          name: "Concurrent VendorBill #{System.unique_integer([:positive])}",
          entity_type: :vendor_bill,
          mode: :scheduled,
          schedule: "* * * * *",
          payload: %{
            "currency" => "USD",
            "total_amount" => "120.00",
            "vendor_id" => vendor.id,
            "lines" => [
              %{
                "amount" => "120.00",
                "account_id" => expense_account_id,
                "description" => "Monthly service",
                "line_key" => "monthly-service",
                "line_ref" => "monthly-service"
              }
            ]
          },
          next_run_at: scheduled_at
        },
        tenant: tenant.id,
        authorize?: false
      )

    job = %Oban.Job{
      args: RecurringVendorBillOccurrence.job_args(template),
      attempt: 1,
      max_attempts: 5
    }

    results =
      1..2
      |> Task.async_stream(
        fn _index -> RecurringTemplateInstantiateWorker.perform(job) end,
        max_concurrency: 2,
        ordered: false,
        timeout: 30_000
      )
      |> Enum.map(fn {:ok, result} -> result end)

    assert results == [:ok, :ok]

    assert [vendor_bill] =
             VendorBill
             |> Ash.read!(tenant: tenant.id, authorize?: false)
             |> Enum.filter(
               &(Map.get(&1.metadata || %{}, "recurring_template_id") == template.id)
             )

    assert tenant_document_count(CanonicalMutation, tenant.id, vendor_bill.id) == 1
    assert tenant_document_count(CanonicalVersion, tenant.id, vendor_bill.id) == 1
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 1

    advanced = Ash.get!(RecurringTemplate, template.id, tenant: tenant.id, authorize?: false)
    assert advanced.occurrence_count == 1
    assert advanced.last_run_at == scheduled_at
    assert DateTime.compare(advanced.next_run_at, DateTime.utc_now()) == :gt

    assert [_policy_job] =
             all_enqueued(worker: RunPoliciesWorker)
             |> Enum.filter(&(&1.args["tenant_id"] == tenant.id))
  end

  defp tenant_document_count(resource, tenant_id, document_id) do
    TenantRecords.count(tenant_id, where(resource, document_id: ^document_id))
  end
end
