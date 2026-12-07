# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.RecurringTemplateInstantiateWorkerTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Ash
  alias Backfill.AccountsFixtures
  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Inbound.Finance.InvoiceWorkflow
  alias Backfill.Notifications
  alias Backfill.Provenance.Codecs.VendorBill, as: VendorBillCodec

  alias Backfill.Provenance.{
    HookExecutionEvidence,
    RecurringInvoiceOccurrence,
    RecurringVendorBillOccurrence
  }

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentLine,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.{Invoice, RecurringTemplate, VendorBill}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.{EmailWorker, RecurringTemplateInstantiateWorker, RunPoliciesWorker}

  test "authenticates one immutable occurrence and advances it atomically exactly once" do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    account_id = revenue_account_id!(tenant.id)
    scheduled_at = DateTime.add(DateTime.utc_now(), -60, :second)

    template =
      create_template!(
        tenant.id,
        invoice_payload(account_id,
          metadata: %{
            "recurring_template_evidence" => %{"forged" => true},
            "mutation_context" => %{"executor_id" => "forged"}
          },
          source_id: "forged-source",
          source_system: "forged"
        ),
        scheduled_at
      )

    args = RecurringInvoiceOccurrence.job_args(template)
    previous_release_digest = System.get_env("BACKFILL_RELEASE_DIGEST")

    on_exit(fn ->
      if previous_release_digest do
        System.put_env("BACKFILL_RELEASE_DIGEST", previous_release_digest)
      else
        System.delete_env("BACKFILL_RELEASE_DIGEST")
      end
    end)

    System.put_env("BACKFILL_RELEASE_DIGEST", "sha256:release-before-recurring")
    assert :ok = perform_job(RecurringTemplateInstantiateWorker, args)

    invoice = recurring_invoice!(tenant.id, template.id)
    mutation = one_for_document!(CanonicalMutation, tenant.id, invoice.id)

    version = TenantRecords.get!(tenant.id, CanonicalVersion, mutation.result_version_id)
    group = TenantRecords.get!(tenant.id, LedgerMutationGroup, mutation.mutation_group_id)
    [line] = document_lines(tenant.id, invoice.id)

    locator = RecurringInvoiceOccurrence.source_locator(template.id, scheduled_at)
    evidence = mutation.command["source_evidence"]

    assert invoice.source_system == "recurring_template"
    assert invoice.source_id == locator["source_id"]
    assert invoice.approval_status == :approved
    assert invoice.metadata["recurring_template_id"] == template.id
    assert invoice.metadata["recurring_run_at"] == DateTime.to_iso8601(scheduled_at)
    assert invoice.metadata["recurring_template_evidence"] == evidence
    refute invoice.metadata["recurring_template_evidence"]["forged"]

    assert group.group_kind == :system
    assert group.initiator_kind == :system
    assert group.initiator_id == template.id
    assert group.executor_id == "recurring-template-invoice"
    assert group.executor_version == "recurring-invoice-v1"
    assert group.accepted_at == scheduled_at
    assert group.status == :committed

    assert mutation.command_codec_version == 8
    assert mutation.group_ordinal == 1
    assert mutation.operation == :create
    assert mutation.target_locator == locator
    assert mutation.command["source_evidence"] == mutation.read_set["source_evidence"]
    assert mutation.command["hook_execution"] == mutation.read_set["hook_execution"]
    assert HookExecutionEvidence.valid_evidence?(mutation.command["hook_execution"])
    assert evidence["state"]["occurrence_count"] == 0
    assert evidence["state"]["scheduled_at"] == DateTime.to_iso8601(scheduled_at)
    assert evidence["state"]["source_locator"]["source_id"] == locator["source_id"]
    assert version.mutation_id == mutation.id
    assert mutation.result_version_id == version.id
    assert version.payload["metadata"]["recurring_template_evidence"] == evidence

    assert line.line_key == "monthly-service"
    assert line.dimensions["account_id"] == account_id
    refute Map.has_key?(line.dimensions, "account_code")

    advanced = recurring_template!(tenant.id, template.id)
    assert advanced.occurrence_count == 1
    assert advanced.last_run_at
    assert advanced.next_run_at
    assert DateTime.compare(advanced.next_run_at, DateTime.utc_now()) == :gt

    assert [policy_job] = policy_jobs(version.id)
    assert policy_job.args["tenant_id"] == tenant.id

    System.put_env("BACKFILL_RELEASE_DIGEST", "sha256:release-after-recurring")
    assert :ok = perform_job(RecurringTemplateInstantiateWorker, args)

    assert recurring_template!(tenant.id, template.id).occurrence_count == 1
    assert count_for_document(CanonicalMutation, tenant.id, invoice.id) == 1
    assert count_for_document(CanonicalVersion, tenant.id, invoice.id) == 1
    assert length(document_lines(tenant.id, invoice.id)) == 1
    assert length(policy_jobs(version.id)) == 1
  end

  test "reminder mode preserves draft-only creation semantics" do
    tenant = TenantsFixtures.tenant_fixture()

    template =
      create_template!(
        tenant.id,
        invoice_payload(),
        DateTime.add(DateTime.utc_now(), -60, :second),
        mode: :reminder
      )

    assert :ok =
             perform_job(
               RecurringTemplateInstantiateWorker,
               RecurringInvoiceOccurrence.job_args(template)
             )

    invoice = recurring_invoice!(tenant.id, template.id)
    mutation = one_for_document!(CanonicalMutation, tenant.id, invoice.id)

    assert invoice.approval_status == :draft
    assert mutation.operation == :create
    refute Map.has_key?(mutation.command, "semantic_action")
  end

  test "equal content at two scheduled times is two explicit occurrences" do
    tenant = TenantsFixtures.tenant_fixture()
    first_at = DateTime.add(DateTime.utc_now(), -60, :second)
    template = create_template!(tenant.id, invoice_payload(), first_at)

    assert :ok =
             perform_job(
               RecurringTemplateInstantiateWorker,
               RecurringInvoiceOccurrence.job_args(template)
             )

    advanced = recurring_template!(tenant.id, template.id)

    assert :ok =
             perform_job(
               RecurringTemplateInstantiateWorker,
               RecurringInvoiceOccurrence.job_args(advanced)
             )

    invoices = recurring_invoices(tenant.id, template.id)
    assert length(invoices) == 2
    assert Enum.uniq(Enum.map(invoices, & &1.source_id)) |> length() == 2
    assert recurring_template!(tenant.id, template.id).occurrence_count == 2
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 2
    assert TenantRecords.count(tenant.id, CanonicalMutation) == 2
    assert length(tenant_policy_jobs(tenant.id)) == 2
  end

  test "an accepted occurrence retries after its template is deleted" do
    tenant = TenantsFixtures.tenant_fixture()

    template =
      create_template!(
        tenant.id,
        invoice_payload(),
        DateTime.add(DateTime.utc_now(), -60, :second)
      )

    args = RecurringInvoiceOccurrence.job_args(template)
    assert :ok = perform_job(RecurringTemplateInstantiateWorker, args)

    invoice = recurring_invoice!(tenant.id, template.id)
    version = one_for_document!(CanonicalVersion, tenant.id, invoice.id)
    Finance.destroy_recurring_template!(template, tenant: tenant.id, authorize?: false)

    assert :ok = perform_job(RecurringTemplateInstantiateWorker, args)
    assert count_for_document(CanonicalMutation, tenant.id, invoice.id) == 1
    assert count_for_document(CanonicalVersion, tenant.id, invoice.id) == 1
    assert length(policy_jobs(version.id)) == 1
  end

  test "changed, paused, deleted, wrong-tenant, wrong-entity, stale, and malformed jobs fail before state" do
    tenant = TenantsFixtures.tenant_fixture()
    other_tenant = TenantsFixtures.tenant_fixture()
    scheduled_at = DateTime.add(DateTime.utc_now(), -60, :second)

    changed = create_template!(tenant.id, invoice_payload(), scheduled_at)
    changed_args = RecurringInvoiceOccurrence.job_args(changed)

    Finance.update_recurring_template!(
      changed,
      %{payload: invoice_payload() |> Map.put("memo", "changed after enqueue")},
      tenant: tenant.id,
      authorize?: false
    )

    assert_job_error(changed_args, :recurring_invoice_template_changed)

    paused = create_template!(tenant.id, invoice_payload(), scheduled_at)
    paused_args = RecurringInvoiceOccurrence.job_args(paused)
    Finance.pause_recurring_template!(paused, tenant: tenant.id, authorize?: false)
    assert_job_error(paused_args, :recurring_invoice_template_inactive)

    deleted = create_template!(tenant.id, invoice_payload(), scheduled_at)
    deleted_args = RecurringInvoiceOccurrence.job_args(deleted)
    Finance.destroy_recurring_template!(deleted, tenant: tenant.id, authorize?: false)
    assert_job_error(deleted_args, :recurring_invoice_template_missing)

    stale = create_template!(tenant.id, invoice_payload(), scheduled_at)

    stale_args =
      stale
      |> RecurringInvoiceOccurrence.job_args()
      |> Map.put(
        "scheduled_at",
        DateTime.add(scheduled_at, -60, :second) |> DateTime.to_iso8601()
      )

    assert_job_error(stale_args, :recurring_invoice_occurrence_stale)

    wrong_tenant = create_template!(tenant.id, invoice_payload(), scheduled_at)

    wrong_tenant_args =
      wrong_tenant
      |> RecurringInvoiceOccurrence.job_args()
      |> Map.put("tenant_id", other_tenant.id)

    assert_job_error(wrong_tenant_args, :recurring_invoice_template_missing)

    wrong_entity =
      Finance.create_recurring_template!(
        %{
          name: "Wrong entity #{System.unique_integer([:positive])}",
          entity_type: :vendor_bill,
          mode: :scheduled,
          schedule: "* * * * *",
          payload: %{},
          next_run_at: scheduled_at
        },
        tenant: tenant.id,
        authorize?: false
      )

    wrong_entity_identity =
      create_template!(tenant.id, invoice_payload(), scheduled_at)

    wrong_entity_args =
      wrong_entity_identity
      |> RecurringInvoiceOccurrence.job_args()
      |> Map.put("template_id", wrong_entity.id)

    assert_job_error(wrong_entity_args, :recurring_invoice_template_entity_mismatch)

    malformed_template =
      create_template!(tenant.id, invoice_payload(), scheduled_at)

    malformed =
      malformed_template
      |> RecurringInvoiceOccurrence.job_args()
      |> Map.delete("scheduled_at")

    assert_job_error(malformed, :recurring_invoice_occurrence_identity_invalid)

    assert recurring_invoices(tenant.id, changed.id) == []
    assert recurring_invoices(tenant.id, paused.id) == []
    assert recurring_invoices(tenant.id, stale.id) == []
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 0
    assert TenantRecords.count(tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 0
  end

  test "Invoice or policy failure rolls back the Invoice and template advancement" do
    tenant = TenantsFixtures.tenant_fixture()
    scheduled_at = DateTime.add(DateTime.utc_now(), -60, :second)
    template = create_template!(tenant.id, invoice_payload(), scheduled_at)
    args = RecurringInvoiceOccurrence.job_args(template)

    assert {:error, {:processing_failed, detail}} =
             InvoiceWorkflow.process_recurring_occurrence(
               tenant,
               args,
               policy_enqueue_fun: fn _version, _tenant_id ->
                 {:error, :injected_policy_failure}
               end
             )

    assert inspect(detail) =~ "injected_policy_failure"
    unchanged = recurring_template!(tenant.id, template.id)
    assert unchanged.occurrence_count == 0
    assert unchanged.last_run_at == nil
    assert unchanged.next_run_at == scheduled_at
    assert recurring_invoices(tenant.id, template.id) == []
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 0
    assert TenantRecords.count(tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 0
    assert tenant_policy_jobs(tenant.id) == []
  end

  test "expected template edits and stale occurrences do not page admins" do
    tenant = TenantsFixtures.tenant_fixture()
    {admin, _tenant_user} = AccountsFixtures.add_user_to_tenant(tenant, role: :admin)
    scheduled_at = DateTime.add(DateTime.utc_now(), -60, :second)
    changed = create_template!(tenant.id, invoice_payload(), scheduled_at)
    changed_args = RecurringInvoiceOccurrence.job_args(changed)

    Finance.update_recurring_template!(
      changed,
      %{payload: Map.put(invoice_payload(), "memo", "edited")},
      tenant: tenant.id,
      authorize?: false
    )

    assert {:error, :recurring_invoice_template_changed} =
             RecurringTemplateInstantiateWorker.perform(%Oban.Job{
               args: changed_args,
               attempt: 1,
               max_attempts: 3
             })

    stale = create_template!(tenant.id, invoice_payload(), scheduled_at)

    stale_args =
      stale
      |> RecurringInvoiceOccurrence.job_args()
      |> Map.put(
        "scheduled_at",
        DateTime.add(scheduled_at, -60, :second) |> DateTime.to_iso8601()
      )

    assert {:error, :recurring_invoice_occurrence_stale} =
             RecurringTemplateInstantiateWorker.perform(%Oban.Job{
               args: stale_args,
               attempt: 1,
               max_attempts: 3
             })

    assert {:ok, []} = Notifications.list_recent(tenant.id, admin.id)
  end

  test "pre-v1 Invoice jobs fail before every state boundary" do
    tenant = TenantsFixtures.tenant_fixture()
    {admin, _tenant_user} = AccountsFixtures.add_user_to_tenant(tenant, role: :admin)

    template =
      create_template!(
        tenant.id,
        invoice_payload(),
        DateTime.add(DateTime.utc_now(), -60, :second)
      )

    assert {:error, :recurring_invoice_pre_v1_retired} =
             perform_job(RecurringTemplateInstantiateWorker, %{
               "template_id" => template.id,
               "tenant_id" => tenant.id
             })

    assert recurring_invoices(tenant.id, template.id) == []
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 0
    assert TenantRecords.count(tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 0
    assert recurring_template!(tenant.id, template.id).occurrence_count == 0
    assert recurring_template!(tenant.id, template.id).last_run_at == nil
    assert tenant_policy_jobs(tenant.id) == []
    assert {:ok, []} = Notifications.list_recent(tenant.id, admin.id)
  end

  test "VendorBill v1 executes exactly once while both pre-v1 lanes remain retired" do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    scheduled_at = DateTime.add(DateTime.utc_now(), -60, :second)
    vendor = create_vendor!(tenant.id)
    account_id = expense_account_id!(tenant.id)
    authenticated = create_vendor_bill_template!(tenant.id, vendor.id, account_id, scheduled_at)
    args = RecurringVendorBillOccurrence.job_args(authenticated)

    assert args["entity_type"] == "vendor_bill"
    assert args["schema_version"] == 1
    assert args["scheduled_at"] == DateTime.to_iso8601(scheduled_at)

    assert {:ok, prepared} = RecurringVendorBillOccurrence.prepare(tenant, args)

    assert get_in(VendorBillCodec.normalize_payload(prepared.payload), [
             "metadata",
             "recurring_template_evidence"
           ]) == prepared.source_evidence

    assert :ok = perform_job(RecurringTemplateInstantiateWorker, args)
    assert :ok = perform_job(RecurringTemplateInstantiateWorker, args)

    assert {:error, :recurring_vendor_bill_pre_v1_retired} =
             perform_job(RecurringTemplateInstantiateWorker, %{
               "execution_lane" => "vendor_bill_legacy_unsupported",
               "template_id" => authenticated.id,
               "tenant_id" => tenant.id
             })

    assert {:error, :recurring_vendor_bill_pre_v1_retired} =
             perform_job(RecurringTemplateInstantiateWorker, %{
               "template_id" => authenticated.id,
               "tenant_id" => tenant.id
             })

    assert [vendor_bill] = recurring_vendor_bills(tenant.id, authenticated.id)
    assert recurring_template!(tenant.id, authenticated.id).occurrence_count == 1
    assert recurring_template!(tenant.id, authenticated.id).last_run_at == scheduled_at
    assert TenantRecords.count(tenant.id, CanonicalMutation) == 1
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 1
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
    assert length(tenant_policy_jobs(tenant.id)) == 1

    mutation = one_for_document!(CanonicalMutation, tenant.id, vendor_bill.id)
    assert mutation.operation == :create
    assert mutation.command["source_evidence"] == mutation.read_set["source_evidence"]
  end

  test "changed, paused, deleted, wrong-tenant, wrong-entity, stale, and malformed VendorBill jobs fail before state" do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    other_tenant = TenantsFixtures.tenant_fixture()
    scheduled_at = DateTime.add(DateTime.utc_now(), -60, :second)
    vendor = create_vendor!(tenant.id)
    account_id = expense_account_id!(tenant.id)

    changed = create_vendor_bill_template!(tenant.id, vendor.id, account_id, scheduled_at)
    changed_args = RecurringVendorBillOccurrence.job_args(changed)

    Finance.update_recurring_template!(
      changed,
      %{payload: Map.put(changed.payload, "memo", "changed after enqueue")},
      tenant: tenant.id,
      authorize?: false
    )

    assert_job_error(changed_args, :recurring_vendor_bill_template_changed)

    paused = create_vendor_bill_template!(tenant.id, vendor.id, account_id, scheduled_at)
    paused_args = RecurringVendorBillOccurrence.job_args(paused)
    Finance.pause_recurring_template!(paused, tenant: tenant.id, authorize?: false)
    assert_job_error(paused_args, :recurring_vendor_bill_template_inactive)

    deleted = create_vendor_bill_template!(tenant.id, vendor.id, account_id, scheduled_at)
    deleted_args = RecurringVendorBillOccurrence.job_args(deleted)
    Finance.destroy_recurring_template!(deleted, tenant: tenant.id, authorize?: false)
    assert_job_error(deleted_args, :recurring_vendor_bill_template_missing)

    stale = create_vendor_bill_template!(tenant.id, vendor.id, account_id, scheduled_at)

    stale_args =
      stale
      |> RecurringVendorBillOccurrence.job_args()
      |> Map.put(
        "scheduled_at",
        DateTime.add(scheduled_at, -60, :second) |> DateTime.to_iso8601()
      )

    assert_job_error(stale_args, :recurring_vendor_bill_occurrence_stale)

    wrong_tenant =
      create_vendor_bill_template!(tenant.id, vendor.id, account_id, scheduled_at)

    wrong_tenant_args =
      wrong_tenant
      |> RecurringVendorBillOccurrence.job_args()
      |> Map.put("tenant_id", other_tenant.id)

    assert_job_error(wrong_tenant_args, :recurring_vendor_bill_template_missing)

    wrong_entity = create_template!(tenant.id, invoice_payload(), scheduled_at)

    wrong_entity_args =
      create_vendor_bill_template!(tenant.id, vendor.id, account_id, scheduled_at)
      |> RecurringVendorBillOccurrence.job_args()
      |> Map.put("template_id", wrong_entity.id)

    assert_job_error(wrong_entity_args, :recurring_vendor_bill_template_entity_mismatch)

    malformed =
      create_vendor_bill_template!(tenant.id, vendor.id, account_id, scheduled_at)
      |> RecurringVendorBillOccurrence.job_args()
      |> Map.delete("scheduled_at")

    assert_job_error(malformed, :recurring_vendor_bill_occurrence_identity_invalid)

    assert recurring_vendor_bills(tenant.id, changed.id) == []
    assert recurring_vendor_bills(tenant.id, paused.id) == []
    assert recurring_vendor_bills(tenant.id, stale.id) == []
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 0
    assert TenantRecords.count(tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 0
    assert tenant_policy_jobs(tenant.id) == []
  end

  test "malformed and retired Invoice identities do not notify or mutate" do
    tenant = TenantsFixtures.tenant_fixture()
    {admin, _tenant_user} = AccountsFixtures.add_user_to_tenant(tenant, role: :admin)

    template =
      create_template!(
        tenant.id,
        %{},
        DateTime.add(DateTime.utc_now(), -60, :second)
      )

    assert {:error, :recurring_invoice_pre_v1_retired} =
             RecurringTemplateInstantiateWorker.perform(%Oban.Job{
               args: %{"template_id" => template.id, "tenant_id" => tenant.id},
               attempt: 1,
               max_attempts: 3
             })

    assert {:error, :recurring_invoice_occurrence_identity_invalid} =
             RecurringTemplateInstantiateWorker.perform(%Oban.Job{
               args: %{
                 "schema_version" => 99,
                 "template_id" => template.id,
                 "tenant_id" => tenant.id
               },
               attempt: 1,
               max_attempts: 3
             })

    assert {:ok, []} = Notifications.list_recent(tenant.id, admin.id)
    assert recurring_invoices(tenant.id, template.id) == []
    assert recurring_template!(tenant.id, template.id).occurrence_count == 0
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 0
    assert TenantRecords.count(tenant.id, CanonicalMutation) == 0
    assert TenantRecords.count(tenant.id, LedgerMutationGroup) == 0
    refute_enqueued(worker: EmailWorker)
  end

  defp create_template!(tenant_id, payload, scheduled_at, opts \\ []) do
    Finance.create_recurring_template!(
      %{
        name: "Monthly Invoice #{System.unique_integer([:positive])}",
        entity_type: :invoice,
        mode: Keyword.get(opts, :mode, :scheduled),
        schedule: "* * * * *",
        payload: payload,
        next_run_at: scheduled_at
      },
      tenant: tenant_id,
      authorize?: false
    )
  end

  defp invoice_payload(account_id \\ nil, opts \\ []) do
    line =
      %{
        "amount" => "120.00",
        "description" => "Monthly service",
        "line_key" => "monthly-service",
        "line_ref" => "monthly-service"
      }
      |> maybe_put("account_id", account_id)

    %{
      "currency" => "USD",
      "total_amount" => "120.00",
      "lines" => [line]
    }
    |> maybe_put("metadata", Keyword.get(opts, :metadata))
    |> maybe_put("source_id", Keyword.get(opts, :source_id))
    |> maybe_put("source_system", Keyword.get(opts, :source_system))
  end

  defp create_vendor_bill_template!(tenant_id, vendor_id, account_id, scheduled_at) do
    Finance.create_recurring_template!(
      %{
        name: "Monthly VendorBill #{System.unique_integer([:positive])}",
        entity_type: :vendor_bill,
        mode: :scheduled,
        schedule: "* * * * *",
        payload: %{
          "currency" => "USD",
          "total_amount" => "100.00",
          "vendor_id" => vendor_id,
          "lines" => [
            %{
              "account_id" => account_id,
              "amount" => "100.00",
              "description" => "Monthly service",
              "line_key" => "monthly-service",
              "line_ref" => "monthly-service"
            }
          ]
        },
        next_run_at: scheduled_at
      },
      tenant: tenant_id,
      authorize?: false
    )
  end

  defp revenue_account_id!(tenant_id) do
    Ledger.list_canonical_accounts!(tenant: tenant_id, authorize?: false)
    |> Enum.find(&(&1.slot == "revenue"))
    |> Map.fetch!(:id)
  end

  defp expense_account_id!(tenant_id) do
    Ledger.list_canonical_accounts!(tenant: tenant_id, authorize?: false)
    |> Enum.find(&(&1.slot == "expense"))
    |> Map.fetch!(:id)
  end

  defp create_vendor!(tenant_id) do
    Ledger.create_canonical_vendor!(
      %{
        tenant_id: tenant_id,
        source_system: "fixture",
        source_id: "recurring-vendor-#{System.unique_integer([:positive])}",
        name: "Recurring Vendor",
        currency: "USD"
      },
      tenant: tenant_id
    )
  end

  defp recurring_invoice!(tenant_id, template_id) do
    tenant_id
    |> recurring_invoices(template_id)
    |> List.first()
    |> case do
      %Invoice{} = invoice -> invoice
      nil -> flunk("expected recurring Invoice for template #{template_id}")
    end
  end

  defp recurring_invoices(tenant_id, template_id) do
    Invoice
    |> Ash.read!(tenant: tenant_id, authorize?: false)
    |> Enum.filter(&(Map.get(&1.metadata || %{}, "recurring_template_id") == template_id))
  end

  defp recurring_vendor_bills(tenant_id, template_id) do
    VendorBill
    |> Ash.read!(tenant: tenant_id, authorize?: false)
    |> Enum.filter(&(Map.get(&1.metadata || %{}, "recurring_template_id") == template_id))
  end

  defp recurring_template!(tenant_id, template_id) do
    RecurringTemplate
    |> Ash.get!(template_id, tenant: tenant_id, authorize?: false)
  end

  defp one_for_document!(resource, tenant_id, document_id) do
    TenantRecords.one!(tenant_id, where(resource, document_id: ^document_id))
  end

  defp count_for_document(resource, tenant_id, document_id) do
    TenantRecords.count(tenant_id, where(resource, document_id: ^document_id))
  end

  defp document_lines(tenant_id, document_id) do
    TenantRecords.all(tenant_id, where(DocumentLine, document_id: ^document_id))
  end

  defp policy_jobs(version_id) do
    all_enqueued(worker: RunPoliciesWorker)
    |> Enum.filter(&(&1.args["version_id"] == version_id))
  end

  defp tenant_policy_jobs(tenant_id) do
    all_enqueued(worker: RunPoliciesWorker)
    |> Enum.filter(&(&1.args["tenant_id"] == tenant_id))
  end

  defp assert_job_error(args, expected) do
    assert {:error, ^expected} = perform_job(RecurringTemplateInstantiateWorker, args)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
