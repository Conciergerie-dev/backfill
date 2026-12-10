# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentApprovalPurchaseTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.DocumentExtractionEvidence
  alias Backfill.Documents.Status
  alias Backfill.Domains.{Finance, Import, Inbox, Ledger, Procurement}
  alias Backfill.Inbox.{DocumentApproval, TaskGenerator}
  alias Backfill.Resources.Attachment
  alias Backfill.Resources.Finance.{Account, Quote, Vendor, VendorBill}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  @request %{request_id: "review-request-purchase", session_digest: String.duplicate("b", 64)}

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})

    %{tenant: tenant, actor: Actor.new(user, tenant, tenant_user)}
  end

  test "approves an invoice document as a vendor bill", context do
    expense = account_by_slot!(context.tenant, "expense")

    {:ok, vendor} =
      Ledger.create_canonical_vendor(
        %{
          tenant_id: context.tenant.id,
          canonical: %{"source_system" => "test", "source_id" => "ovh", "name" => "OVH"}
        },
        tenant: context.tenant.id,
        actor: context.actor
      )

    {task, upload} = document_task!(context.tenant, %{"document_type" => "invoice"})

    assert {:ok, result} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :vendor_bill,
               vendor_bill_payload(expense.id, %{"vendor_id" => vendor.id}),
               context.actor,
               @request
             )

    bill = Procurement.get_canonical_vendor_bill!(result.document_id, tenant: context.tenant.id)
    assert Decimal.equal?(bill.total_amount, Decimal.new("24.00"))
    assert bill.currency == "EUR"
    assert bill.due_date == ~D[2026-12-31]
    assert bill.vendor_id == vendor.id
    assert bill.approval_status == :draft
    assert Decimal.equal?(bill.subtotal, Decimal.new("24.00"))
    assert [%Attachment{record_type: "vendor_bill"}] = attachments(context.tenant.id, bill.id)

    task = Inbox.get_task!(task.id, tenant: context.tenant.id)
    assert task.status == :resolved
    state = task.metadata["document_approval_completion"]["state"]
    assert state["document_kind"] == "vendor_bill"
    assert state["document_id"] == bill.id
    assert Status.for_upload(context.tenant, upload).proof == "invoice"
  end

  test "approves a receipt document as a vendor bill marked proof receipt", context do
    expense = account_by_slot!(context.tenant, "expense")
    {task, upload} = document_task!(context.tenant, %{"document_type" => "receipt"})

    assert {:ok, result} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :vendor_bill,
               vendor_bill_payload(expense.id, %{
                 "vendor_name" => "Boulangerie",
                 "metadata" => %{"proof" => "receipt"}
               }),
               context.actor,
               @request
             )

    bill = Procurement.get_canonical_vendor_bill!(result.document_id, tenant: context.tenant.id)
    assert bill.metadata["proof"] == "receipt"
    assert bill.approval_status == :draft
    assert Status.for_upload(context.tenant, upload).proof == "receipt"
  end

  test "a vendor bill without due date falls back to the bill date and creates its vendor",
       context do
    expense = account_by_slot!(context.tenant, "expense")
    {task, _upload} = document_task!(context.tenant, %{"document_type" => "invoice"})

    payload =
      vendor_bill_payload(expense.id, %{"vendor_name" => "Free Pro"})
      |> Map.delete("due_date")

    assert {:ok, result} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :vendor_bill,
               payload,
               context.actor,
               @request
             )

    bill = Procurement.get_canonical_vendor_bill!(result.document_id, tenant: context.tenant.id)
    assert bill.due_date == ~D[2026-12-01]

    vendor =
      TenantRecords.all(
        context.tenant.id,
        from(row in Vendor, where: row.tenant_id == ^context.tenant.id and row.name == "Free Pro")
      )

    assert [%Vendor{id: vendor_id}] = vendor
    assert bill.vendor_id == vendor_id
  end

  test "approves a quote document as a quote", context do
    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: context.tenant.id,
          canonical: %{"source_system" => "test", "source_id" => "client-x", "name" => "Client X"}
        },
        tenant: context.tenant.id,
        actor: context.actor
      )

    {task, upload} = document_task!(context.tenant, %{"document_type" => "quote"})

    payload = %{
      "document_number" => "D-2026-014",
      "currency" => "EUR",
      "total_amount" => "4200.00",
      "customer_id" => customer.id,
      "issued_at" => "2026-11-20",
      "expires_at" => "2026-12-20",
      "lines" => [
        %{"line_key" => "quote-line-1", "description" => "Mission", "amount" => "4200.00"}
      ]
    }

    assert {:ok, result} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :quote,
               payload,
               context.actor,
               @request
             )

    quote = Procurement.get_canonical_quote!(result.document_id, tenant: context.tenant.id)
    assert quote.customer_id == customer.id
    assert Decimal.equal?(quote.total_amount, Decimal.new("4200.00"))
    assert [%Attachment{record_type: "quote"}] = attachments(context.tenant.id, quote.id)

    state =
      Inbox.get_task!(task.id, tenant: context.tenant.id).metadata[
        "document_approval_completion"
      ]["state"]

    assert state["document_kind"] == "quote"
    assert state["document_id"] == quote.id
    assert Status.for_upload(context.tenant, upload).proof == nil
  end

  test "vendor_bill requires an invoice or receipt document and quote a quote document",
       context do
    expense = account_by_slot!(context.tenant, "expense")
    {quote_task, _} = document_task!(context.tenant, %{"document_type" => "quote"})
    {invoice_task, _} = document_task!(context.tenant, %{"document_type" => "invoice"})

    assert {:error, :document_approval_kind_changed} =
             DocumentApproval.approve(
               context.tenant,
               quote_task.id,
               :vendor_bill,
               vendor_bill_payload(expense.id, %{"vendor_name" => "X"}),
               context.actor,
               @request
             )

    assert {:error, :document_approval_kind_changed} =
             DocumentApproval.approve(
               context.tenant,
               invoice_task.id,
               :quote,
               %{"customer_name" => "X", "lines" => []},
               context.actor,
               @request
             )

    assert TenantRecords.count(context.tenant.id, VendorBill) == 0
    assert TenantRecords.count(context.tenant.id, Quote) == 0
  end

  test "approving a vendor bill twice is idempotent", context do
    expense = account_by_slot!(context.tenant, "expense")
    {task, _upload} = document_task!(context.tenant, %{"document_type" => "invoice"})
    payload = vendor_bill_payload(expense.id, %{"vendor_name" => "OVH"})

    approve = fn ->
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :vendor_bill,
        payload,
        context.actor,
        @request
      )
    end

    assert {:ok, first} = approve.()

    assert {:ok, second} = approve.()
    assert first.document_id == second.document_id
    assert TenantRecords.count(context.tenant.id, VendorBill) == 1
    assert length(attachments(context.tenant.id, first.document_id)) == 1
  end

  test "a vendor bill line must use an active account of the company", context do
    {task, _upload} = document_task!(context.tenant, %{"document_type" => "invoice"})

    assert {:error, :document_approval_account_changed} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :vendor_bill,
               vendor_bill_payload(Ecto.UUID.generate(), %{"vendor_name" => "OVH"}),
               context.actor,
               @request
             )

    assert TenantRecords.count(context.tenant.id, VendorBill) == 0
  end

  defp vendor_bill_payload(account_id, party) do
    Map.merge(
      %{
        "document_number" => "F-2026-77",
        "currency" => "EUR",
        "total_amount" => "24.00",
        "bill_date" => "2026-12-01",
        "due_date" => "2026-12-31",
        "lines" => [
          %{
            "line_key" => "bill-line-1",
            "description" => "Hébergement",
            "amount" => "24.00",
            "account_id" => account_id
          }
        ]
      },
      party
    )
  end

  defp document_task!(tenant, extracted) do
    bytes = "document-review-fixture-#{System.unique_integer([:positive])}"
    path = Path.join(System.tmp_dir!(), "document-review-#{Ecto.UUID.generate()}.pdf")
    File.write!(path, bytes)
    on_exit(fn -> File.rm(path) end)

    upload =
      Import.create_upload!(
        %{tenant_id: tenant.id, filename: "review.pdf", content_type: "application/pdf"},
        tenant: tenant.id
      )

    upload =
      Import.mark_upload_uploaded!(
        upload,
        %{
          storage_path: path,
          byte_size: byte_size(bytes),
          sha256: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
        },
        tenant: tenant.id
      )

    extraction =
      DocumentExtractionEvidence.extraction(
        extracted,
        "test-document-model",
        String.duplicate("d", 64)
      )

    {:ok, task} =
      TaskGenerator.create_from_document_extraction(upload, extracted,
        tenant_id: tenant.id,
        extraction_evidence: extraction
      )

    {:ok, metadata} = DocumentExtractionEvidence.finalize(task, upload)

    {:ok, task} =
      Inbox.update_task(task, %{metadata: metadata}, tenant: tenant.id, authorize?: false)

    upload_metadata = DocumentExtractionEvidence.upload_metadata(upload, task.metadata)

    upload =
      Import.mark_document_extraction_committed!(upload, %{meta: upload_metadata},
        tenant: tenant.id,
        authorize?: false
      )

    {task, upload}
  end

  defp attachments(tenant_id, record_id) do
    TenantRecords.all(
      tenant_id,
      from(row in Attachment, where: row.tenant_id == ^tenant_id and row.record_id == ^record_id)
    )
  end

  defp account_by_slot!(tenant, slot) do
    Account
    |> Ash.Query.for_read(:by_slot, %{slot: slot})
    |> Ash.read_one!(tenant: tenant.id)
  end
end
