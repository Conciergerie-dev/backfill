# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.OpeningBalanceServiceTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Finance.OpeningBalanceService
  alias Backfill.Inbound.Finance.InvoiceWorkflow

  alias Backfill.Provenance.{
    GlMutationRegistry,
    HookExecutionEvidence,
    OpeningBalanceOccurrence
  }

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentLine,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.{Invoice, VendorBill, VendorCredit}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Backfill.Workers.RunPoliciesWorker

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

    opening_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "fixture",
          source_id: "opening-balance-equity",
          name: "Opening Balance Equity",
          type: "equity",
          slot: "opening_balance_equity",
          active: true
        },
        tenant: tenant.id
      )

    {:ok, opening_account: opening_account, tenant: tenant}
  end

  test "customer commands authenticate exact reads and retry exactly once", %{
    opening_account: opening_account,
    tenant: tenant
  } do
    customer = create_customer!(tenant)

    assert {:ok, invoice} =
             OpeningBalanceService.create_customer_opening_balance(
               tenant.id,
               customer.id,
               "1500.00",
               ~D[2026-01-01],
               "usd"
             )

    assert invoice.customer_id == customer.id
    assert invoice.tenant_id == tenant.id
    assert invoice.source_system == "opening_balance"
    assert invoice.document_date == ~D[2026-01-01]
    assert invoice.currency == "USD"
    assert invoice.approval_status == :approved
    assert invoice.payment_status == :unpaid
    assert Decimal.equal?(invoice.total_amount, Decimal.new("1500"))
    assert Decimal.equal?(invoice.balance_due, Decimal.new("1500"))

    mutation = one_for_document!(CanonicalMutation, tenant.id, invoice.id)
    version = TenantRecords.get!(tenant.id, CanonicalVersion, mutation.result_version_id)
    group = TenantRecords.get!(tenant.id, LedgerMutationGroup, mutation.mutation_group_id)
    [line] = document_lines(tenant.id, invoice.id)
    evidence = mutation.command["source_evidence"]
    state = evidence["state"]

    assert group.group_kind == :system
    assert group.initiator_kind == :system
    assert group.initiator_id == customer.id
    assert group.executor_id == "opening-balance-command"
    assert group.executor_version == "opening-balance-v1"
    assert group.status == :committed
    assert group.parent_group_id == nil
    assert group.root_group_id == nil

    assert mutation.command_codec_version == 9
    assert mutation.operation == :create
    assert mutation.group_ordinal == 1
    assert mutation.causation_mutation_id == nil
    assert mutation.root_mutation_id == nil
    assert mutation.command["source_evidence"] == mutation.read_set["source_evidence"]
    assert mutation.command["hook_execution"] == mutation.read_set["hook_execution"]
    assert HookExecutionEvidence.valid_evidence?(mutation.command["hook_execution"])
    assert OpeningBalanceOccurrence.valid_source_evidence?(evidence)
    assert evidence["kind"] == "opening_balance_command"
    assert evidence["schema_version"] == 1
    assert state["tenant_id"] == tenant.id
    assert state["resource"] == "invoice"
    assert state["entity"]["entity_id"] == customer.id
    assert state["entity"]["entity_type"] == "customer"
    assert state["entity"]["tenant_id"] == tenant.id
    assert state["source_command"]["command_type"] == "customer_create"
    assert state["opening_balance_account"]["account_id"] == opening_account.id
    assert state["stable_line_id"] == "opening-balance-equity"

    assert mutation.target_locator ==
             OpeningBalanceOccurrence.source_locator(:customer, customer.id, ~D[2026-01-01])

    assert version.mutation_id == mutation.id
    assert line.line_key == "opening-balance-equity"
    assert line.dimensions["account_id"] == opening_account.id
    refute Map.has_key?(line.dimensions, "account_code")

    assert [policy_job] = policy_jobs(version.id)
    assert policy_job.args["tenant_id"] == tenant.id

    assert {:ok, retried} =
             OpeningBalanceService.create_customer_opening_balance(
               tenant.id,
               customer.id,
               Decimal.new("1500.0"),
               ~D[2026-01-01],
               "USD"
             )

    assert retried.id == invoice.id

    assert {:error, :opening_balance_target_command_conflict} =
             OpeningBalanceService.create_customer_opening_balance(
               tenant.id,
               customer.id,
               "1600",
               ~D[2026-01-01],
               "USD"
             )

    assert document_count(Invoice, tenant.id) == 1
    assert document_count(CanonicalMutation, tenant.id) == 1
    assert document_count(CanonicalVersion, tenant.id) == 1
    assert document_count(LedgerMutationGroup, tenant.id) == 1
    assert length(policy_jobs(version.id)) == 1
  end

  test "negative customer commands use CreditMemo with retained opening evidence", %{
    opening_account: opening_account,
    tenant: tenant
  } do
    customer = create_customer!(tenant)

    assert {:ok, credit_memo} =
             OpeningBalanceService.create_customer_opening_balance(
               tenant.id,
               customer.id,
               "-350.00",
               ~D[2026-01-15],
               "USD"
             )

    assert credit_memo.customer_id == customer.id
    assert credit_memo.approval_status == :approved
    assert credit_memo.application_status == :open
    assert Decimal.equal?(credit_memo.total_amount, Decimal.new("350"))
    assert Decimal.equal?(credit_memo.amount_remaining, Decimal.new("350"))

    mutation = one_for_document!(CanonicalMutation, tenant.id, credit_memo.id)
    version = TenantRecords.get!(tenant.id, CanonicalVersion, mutation.result_version_id)
    [line] = document_lines(tenant.id, credit_memo.id)
    evidence = mutation.command["source_evidence"]

    assert mutation.command_codec_version == 6
    assert mutation.document_type == "finance.credit_memo"
    assert mutation.command["source_evidence"] == mutation.read_set["source_evidence"]
    assert OpeningBalanceOccurrence.valid_source_evidence?(evidence)
    assert evidence["state"]["resource"] == "credit_memo"
    assert evidence["state"]["amount"] == "350"
    assert evidence["state"]["opening_balance_account"]["account_id"] == opening_account.id
    assert line.dimensions["account_id"] == opening_account.id
    assert length(policy_jobs(version.id)) == 1
  end

  test "equal-content commands for different entities remain explicit occurrences", %{
    tenant: tenant
  } do
    first = create_customer!(tenant)
    second = create_customer!(tenant)

    assert {:ok, first_invoice} =
             OpeningBalanceService.create_customer_opening_balance(
               tenant.id,
               first.id,
               "100",
               ~D[2026-01-01],
               "USD"
             )

    assert {:ok, second_invoice} =
             OpeningBalanceService.create_customer_opening_balance(
               tenant.id,
               second.id,
               "100.00",
               ~D[2026-01-01],
               "USD"
             )

    refute first_invoice.id == second_invoice.id
    refute first_invoice.source_id == second_invoice.source_id
    assert document_count(Invoice, tenant.id) == 2
    assert document_count(CanonicalMutation, tenant.id) == 2
    assert document_count(LedgerMutationGroup, tenant.id) == 2
  end

  test "changed authority and policy failure roll every effect back", %{
    opening_account: opening_account,
    tenant: tenant
  } do
    changed_customer = create_customer!(tenant)

    assert {:ok, prepared} =
             OpeningBalanceOccurrence.prepare(
               tenant.id,
               :customer,
               changed_customer.id,
               :invoice,
               "125",
               ~D[2026-02-01],
               "USD"
             )

    inactive_account =
      Ledger.update_canonical_account!(opening_account, %{active: false},
        tenant: tenant.id,
        authorize?: false
      )

    assert {:error, {:processing_failed, detail}} =
             InvoiceWorkflow.process(
               tenant,
               prepared.payload,
               atomic_companion: prepared.atomic_companion,
               command_action: :create,
               default_connection?: false,
               finalize_mutation_group?: true,
               mutation_context: prepared.mutation_context,
               mutation_event: prepared.mutation_event,
               quarantine?: false,
               reactor_async?: false,
               source_evidence: prepared.source_evidence,
               workflow_tracking?: false
             )

    assert inspect(detail) =~ "opening_balance_account_changed"
    assert_no_provenance_state(tenant.id)
    assert document_count(Invoice, tenant.id) == 0

    Ledger.update_canonical_account!(inactive_account, %{active: true},
      tenant: tenant.id,
      authorize?: false
    )

    rollback_customer = create_customer!(tenant)

    assert {:error, {:processing_failed, policy_detail}} =
             OpeningBalanceService.create_customer_opening_balance(
               tenant.id,
               rollback_customer.id,
               "240",
               ~D[2026-02-02],
               "USD",
               policy_enqueue_fun: fn _version, _tenant_id ->
                 {:error, :injected_opening_balance_policy_failure}
               end
             )

    assert inspect(policy_detail) =~ "injected_opening_balance_policy_failure"
    assert_no_provenance_state(tenant.id)
    assert document_count(Invoice, tenant.id) == 0
    assert tenant_policy_jobs(tenant.id) == []
  end

  test "cross-tenant, malformed, and no-op commands cannot mutate", %{
    tenant: tenant
  } do
    customer = create_customer!(tenant)
    vendor = create_vendor!(tenant)
    other_tenant = TenantsFixtures.tenant_fixture()

    assert {:error, :opening_balance_entity_missing} =
             OpeningBalanceService.create_customer_opening_balance(
               other_tenant.id,
               customer.id,
               "10",
               ~D[2026-03-01],
               "USD"
             )

    assert {:error, :opening_balance_source_command_mismatch} =
             OpeningBalanceService.create_vendor_opening_balance(
               tenant.id,
               vendor.id,
               vendor.source_id <> "-forged",
               "10",
               ~D[2026-03-01],
               "USD"
             )

    for amount <- [nil, "", "not-a-number", "0", Decimal.new("0")] do
      assert :skip =
               OpeningBalanceService.create_customer_opening_balance(
                 tenant.id,
                 customer.id,
                 amount,
                 ~D[2026-03-01],
                 "USD"
               )
    end

    assert {:error, :opening_balance_options_invalid} =
             OpeningBalanceService.create_customer_opening_balance(
               tenant.id,
               customer.id,
               "10",
               ~D[2026-03-01],
               "USD",
               mutation_context: :forged
             )

    assert_no_provenance_state(tenant.id)
    assert_no_provenance_state(other_tenant.id)
    assert document_count(Invoice, tenant.id) == 0
    assert document_count(VendorBill, tenant.id) == 0
  end

  test "vendor commands authenticate both registered resources and retry exactly once", %{
    opening_account: opening_account,
    tenant: tenant
  } do
    vendor = create_vendor!(tenant)

    assert GlMutationRegistry.registered_spec?(Backfill.Provenance.Specs.VendorBill)
    assert GlMutationRegistry.registered_spec?(Backfill.Provenance.Specs.VendorCredit)

    assert {:ok, vendor_bill} =
             OpeningBalanceService.create_vendor_opening_balance(
               tenant.id,
               vendor.id,
               vendor.source_id,
               "500",
               ~D[2026-04-01],
               "USD"
             )

    assert {:ok, retried_bill} =
             OpeningBalanceService.create_vendor_opening_balance(
               tenant.id,
               vendor.id,
               vendor.source_id,
               Decimal.new("500.0"),
               ~D[2026-04-01],
               "usd"
             )

    assert retried_bill.id == vendor_bill.id
    assert vendor_bill.vendor_id == vendor.id
    assert vendor_bill.approval_status == :approved
    assert vendor_bill.payment_status == :unpaid
    assert Decimal.equal?(vendor_bill.amount_remaining, Decimal.new("500"))

    assert {:ok, vendor_credit} =
             OpeningBalanceService.create_vendor_opening_balance(
               tenant.id,
               vendor.id,
               vendor.source_id,
               "-500",
               ~D[2026-04-02],
               "USD"
             )

    assert vendor_credit.vendor_id == vendor.id
    assert vendor_credit.approval_status == :approved
    assert vendor_credit.application_status == :open
    assert Decimal.equal?(vendor_credit.amount_remaining, Decimal.new("500"))

    for document <- [vendor_bill, vendor_credit] do
      mutation = one_for_document!(CanonicalMutation, tenant.id, document.id)
      version = TenantRecords.get!(tenant.id, CanonicalVersion, mutation.result_version_id)
      [line] = document_lines(tenant.id, document.id)

      assert mutation.operation == :create
      assert mutation.command["source_evidence"] == mutation.read_set["source_evidence"]
      assert OpeningBalanceOccurrence.valid_source_evidence?(mutation.command["source_evidence"])

      assert mutation.command["source_evidence"]["state"]["entity"]["entity_id"] == vendor.id
      assert line.dimensions["account_id"] == opening_account.id
      refute Map.has_key?(line.dimensions, "account_code")
      assert length(policy_jobs(version.id)) == 1
    end

    assert document_count(VendorBill, tenant.id) == 1
    assert document_count(VendorCredit, tenant.id) == 1
    assert document_count(CanonicalMutation, tenant.id) == 2
    assert document_count(CanonicalVersion, tenant.id) == 2
    assert document_count(LedgerMutationGroup, tenant.id) == 2
  end

  defp create_customer!(tenant) do
    Finance.create_canonical_customer!(
      %{
        tenant_id: tenant.id,
        canonical: %{
          "source_system" => "manual",
          "source_id" => "customer-#{System.unique_integer([:positive])}",
          "name" => "Opening Balance Customer",
          "currency" => "USD"
        }
      },
      tenant: tenant.id
    )
  end

  defp create_vendor!(tenant) do
    Ledger.create_canonical_vendor!(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "vendor-#{System.unique_integer([:positive])}",
        name: "Opening Balance Vendor",
        currency: "USD"
      },
      tenant: tenant.id
    )
  end

  defp one_for_document!(resource, tenant_id, document_id) do
    TenantRecords.one!(tenant_id, where(resource, document_id: ^document_id))
  end

  defp document_lines(tenant_id, document_id) do
    TenantRecords.all(tenant_id, where(DocumentLine, document_id: ^document_id))
  end

  defp document_count(resource, tenant_id), do: TenantRecords.count(tenant_id, resource)

  defp policy_jobs(version_id) do
    all_enqueued(worker: RunPoliciesWorker)
    |> Enum.filter(&(&1.args["version_id"] == version_id))
  end

  defp tenant_policy_jobs(tenant_id) do
    all_enqueued(worker: RunPoliciesWorker)
    |> Enum.filter(&(&1.args["tenant_id"] == tenant_id))
  end

  defp assert_no_provenance_state(tenant_id) do
    assert document_count(CanonicalMutation, tenant_id) == 0
    assert document_count(CanonicalVersion, tenant_id) == 0
    assert document_count(LedgerMutationGroup, tenant_id) == 0
  end
end
