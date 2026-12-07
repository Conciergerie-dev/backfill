# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbox.DocumentApprovalTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.DocumentExtractionEvidence
  alias Backfill.Domains.{Finance, Import, Inbox}
  alias Backfill.Inbox.{DocumentApproval, TaskGenerator}
  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.Repo

  alias Backfill.Resources.{
    Attachment,
    CanonicalMutation,
    CanonicalVersion,
    DocumentLine,
    LedgerMutationGroup,
    PolicyRun,
    TenantUser,
    WorkflowExecution
  }

  alias Backfill.Resources.Finance.{
    Account,
    Expense,
    Invoice,
    JournalEntry,
    JournalEntryLine
  }

  alias Backfill.Resources.Inbox.Task
  alias Backfill.Storage
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    actor = Actor.new(user, tenant, tenant_user)

    %{tenant: tenant, user: user, actor: actor}
  end

  test "invoice approval binds actor, extraction, UUID reads, target, and exact retry", context do
    revenue = account_by_slot!(context.tenant, "revenue")

    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "document-review-customer",
            "name" => "Reviewed Customer"
          }
        },
        tenant: context.tenant.id,
        actor: context.actor
      )

    {task, upload} =
      document_task!(context.tenant, %{
        "document_type" => "invoice",
        "invoice_number" => "INV-REVIEW-1",
        "currency" => "USD",
        "total_amount" => "42.00",
        "line_items" => [%{"description" => "Service", "amount" => "42.00"}]
      })

    payload = %{
      "document_number" => "INV-REVIEW-1",
      "currency" => "USD",
      "total_amount" => "42.00",
      "status" => "open",
      "customer_id" => customer.id,
      "customer_name" => customer.name,
      "issued_at" => "2026-07-31T00:00:00Z",
      "lines" => [
        %{
          "line_key" => "document-review-line-1",
          "line_type" => "line_item",
          "description" => "Service",
          "amount" => "42.00",
          "quantity" => "2",
          "unit_price" => "21.00",
          "item_id" => Ecto.UUID.generate(),
          "account_id" => revenue.id
        }
      ]
    }

    request = %{request_id: "review-request-1", session_digest: String.duplicate("a", 64)}

    assert {:ok, first} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :invoice,
               payload,
               context.actor,
               request
             )

    assert {:ok, second} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :invoice,
               payload,
               context.actor,
               request
             )

    assert first.document_id == second.document_id

    assert TenantRecords.count(context.tenant.id, Invoice) == 1

    invoice = TenantRecords.get!(context.tenant.id, Invoice, first.document_id)

    assert [attachment] = source_attachments(context.tenant.id, invoice.id)
    assert attachment.record_type == "invoice"
    assert attachment.kind == "attachment"
    assert attachment.filename == upload.filename
    assert attachment.content_type == upload.content_type
    assert attachment.meta["source_upload_id"] == upload.id
    assert invoice.attachment_storage_path == attachment.storage_path
    assert invoice.attachment_filename == upload.filename
    assert invoice.attachment_content_type == upload.content_type

    assert Storage.get_attachment(attachment.storage_path) ==
             {:ok, File.read!(upload.storage_path)}

    resolved = Inbox.get_task!(task.id, tenant: context.tenant.id, actor: context.actor)
    assert resolved.status == :resolved
    assert resolved.resolved_by_id == context.user.id

    mutation =
      TenantRecords.one!(
        context.tenant.id,
        from(row in CanonicalMutation,
          where: row.tenant_id == ^context.tenant.id and row.document_id == ^first.document_id
        )
      )

    group = TenantRecords.get!(context.tenant.id, LedgerMutationGroup, mutation.mutation_group_id)
    version = TenantRecords.get!(context.tenant.id, CanonicalVersion, mutation.result_version_id)
    evidence = mutation.read_set["source_evidence"]
    [command_line] = mutation.command["input_payload"]["lines"]

    assert group.actor_id == context.user.id
    assert group.group_kind == :ui
    assert mutation.outcome == :version_created
    assert version.provenance_coverage_state == :covered
    assert DocumentApproval.valid_source_evidence?(evidence)
    assert evidence["state"]["task_id"] == task.id
    assert evidence["state"]["file"]["upload_id"] == task.source_id
    assert evidence["state"]["authoritative_reads"]["customer"]["record"]["id"] == customer.id
    assert [%{"account_id" => account_id}] = evidence["state"]["authoritative_reads"]["accounts"]
    assert account_id == revenue.id
    assert evidence["state"]["target"]["expected_head"] == nil
    assert command_line["unit_amount"] == "21.00"
    assert command_line["product_id"] == payload["lines"] |> hd() |> Map.fetch!("item_id")

    assert evidence["state"]["reviewed_payload_digest"] ==
             CanonicalJSON.sha256(mutation.command["input_payload"])

    assert mutation.read_set["document_head"] == nil

    Repo.with_tenant(context.tenant.id, fn ->
      assert {1, _} =
               Repo.update_all(from(row in CanonicalVersion, where: row.id == ^version.id),
                 set: [latest: false]
               )
    end)

    assert {:error, :document_approval_target_changed} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :invoice,
               payload,
               context.actor,
               request
             )
  end

  test "expense approval uses authoritative account IDs and no atomic companion", context do
    expense_account = account_by_slot!(context.tenant, "expense")
    cash_account = account_by_slot!(context.tenant, "cash")
    second_line_account = account_by_slot!(context.tenant, "revenue")

    {task, upload} =
      document_task!(context.tenant, %{
        "document_type" => "receipt",
        "merchant_name" => "Corner Store",
        "receipt_date" => "2026-07-30",
        "receipt_total" => "18.75",
        "payment_method" => "cash"
      })

    payload = %{
      "amount" => "18.75",
      "total_amount" => "18.75",
      "currency" => "USD",
      "vendor_name" => "Corner Store",
      "description" => "Corner Store",
      "expense_date" => "2026-07-30",
      "payment_method" => "cash",
      "expense_account_id" => expense_account.id,
      "payment_account_id" => cash_account.id,
      "lines" => [
        %{
          "line_key" => "document-review-line-1",
          "description" => "Corner Store",
          "amount" => "10.00",
          "expense_account_id" => expense_account.id
        },
        %{
          "line_key" => "document-review-line-2",
          "description" => "Second category",
          "amount" => "8.75",
          "expense_account_id" => second_line_account.id
        }
      ]
    }

    assert {:ok, result} =
             DocumentApproval.approve(
               context.tenant,
               task.id,
               :expense,
               payload,
               context.actor,
               %{request_id: "expense-request-1", session_digest: String.duplicate("b", 64)}
             )

    expense = TenantRecords.get!(context.tenant.id, Expense, result.document_id)
    mutation = TenantRecords.get!(context.tenant.id, CanonicalMutation, result.mutation_id)
    evidence = mutation.read_set["source_evidence"]

    assert expense.expense_account_id == expense_account.id
    assert expense.payment_account_id == cash_account.id

    assert [receipt] = source_attachments(context.tenant.id, expense.id)
    assert receipt.record_type == "expense"
    assert receipt.kind == "receipt"
    assert receipt.meta["source_upload_id"] == upload.id
    assert expense.receipt_storage_path == receipt.storage_path
    assert expense.receipt_filename == upload.filename
    assert Storage.get_attachment(receipt.storage_path) == {:ok, File.read!(upload.storage_path)}
    assert is_nil(mutation.root_mutation_id)
    assert is_nil(mutation.causation_mutation_id)
    assert mutation.mutation_group_id
    assert evidence["state"]["document_kind"] == "expense"

    assert evidence["state"]["authoritative_reads"]["lines"] == [
             %{
               "ordinal" => 0,
               "line_key" => "document-review-line-1",
               "account_id" => expense_account.id
             },
             %{
               "ordinal" => 1,
               "line_key" => "document-review-line-2",
               "account_id" => second_line_account.id
             }
           ]

    assert evidence["state"]["authoritative_reads"]["header_accounts"] == %{
             "expense_account_id" => expense_account.id,
             "payment_account_id" => cash_account.id
           }

    refute Map.has_key?(mutation.command, "atomic_companion")
  end

  test "fails closed on cross-tenant actor, upload drift, and account drift", context do
    revenue = account_by_slot!(context.tenant, "revenue")
    other_tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    other_revenue = account_by_slot!(other_tenant, "revenue")

    {other_user, _tenant, other_tenant_user} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: other_tenant})

    other_actor = Actor.new(other_user, other_tenant, other_tenant_user)

    {:ok, other_customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: other_tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "cross-tenant-review-customer",
            "name" => "Wrong Tenant Customer"
          }
        },
        tenant: other_tenant.id,
        actor: other_actor
      )

    {task, upload} = document_task!(context.tenant, %{"document_type" => "invoice"})

    {other_task, _other_upload} =
      document_task!(other_tenant, %{"document_type" => "invoice"})

    payload = invoice_payload(revenue.id)
    request = %{request_id: "tamper-request", session_digest: String.duplicate("c", 64)}

    assert_rejected_unchanged(context.tenant.id, task.id, fn ->
      DocumentApproval.approve(
        context.tenant,
        other_task.id,
        :invoice,
        payload,
        context.actor,
        request
      )
    end)

    assert_rejected_unchanged(context.tenant.id, task.id, fn ->
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :invoice,
        payload
        |> Map.put("customer_id", other_customer.id)
        |> Map.put("customer_name", other_customer.name),
        context.actor,
        request
      )
    end)

    assert_rejected_unchanged(context.tenant.id, task.id, fn ->
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :invoice,
        payload,
        other_actor,
        request
      )
    end)

    assert_rejected_unchanged(context.tenant.id, task.id, fn ->
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :invoice,
        invoice_payload(other_revenue.id),
        context.actor,
        request
      )
    end)

    original_metadata = task.metadata

    assert {:ok, tampered_task} =
             Inbox.update_task(
               task,
               %{metadata: Map.put(task.metadata, "document_type", "receipt")},
               tenant: context.tenant.id,
               actor: context.actor
             )

    assert_rejected_unchanged(context.tenant.id, task.id, fn ->
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :invoice,
        payload,
        context.actor,
        request
      )
    end)

    assert {:ok, task} =
             Inbox.update_task(
               tampered_task,
               %{metadata: original_metadata},
               tenant: context.tenant.id,
               actor: context.actor
             )

    Repo.with_tenant(context.tenant.id, fn ->
      assert {1, _} =
               Repo.update_all(
                 from(row in Backfill.Resources.Upload, where: row.id == ^upload.id),
                 set: [sha256: String.duplicate("f", 64)]
               )
    end)

    assert_rejected_unchanged(context.tenant.id, task.id, fn ->
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :invoice,
        payload,
        context.actor,
        request
      )
    end)

    Repo.with_tenant(context.tenant.id, fn ->
      assert {1, _} =
               Repo.update_all(
                 from(row in Backfill.Resources.Upload, where: row.id == ^upload.id),
                 set: [
                   sha256:
                     :crypto.hash(:sha256, File.read!(upload.storage_path))
                     |> Base.encode16(case: :lower)
                 ]
               )
    end)

    Repo.with_tenant(context.tenant.id, fn ->
      assert {1, _} =
               Repo.update_all(from(row in Account, where: row.id == ^revenue.id),
                 set: [active: false]
               )
    end)

    assert_rejected_unchanged(context.tenant.id, task.id, fn ->
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :invoice,
        payload,
        context.actor,
        request
      )
    end)

    Repo.with_tenant(context.tenant.id, fn ->
      assert {1, _} =
               Repo.update_all(
                 from(row in TenantUser, where: row.id == ^context.actor.tenant_user.id),
                 set: [role: :viewer]
               )
    end)

    assert_rejected_unchanged(context.tenant.id, task.id, fn ->
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :invoice,
        payload,
        context.actor,
        request
      )
    end)

    assert Inbox.get_task!(task.id, tenant: context.tenant.id).status == :open

    assert TenantRecords.count(context.tenant.id, Invoice) == 0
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

  defp invoice_payload(account_id) do
    %{
      "document_number" => "INV-TAMPER",
      "currency" => "USD",
      "total_amount" => "10.00",
      "status" => "open",
      "issued_at" => "2026-07-31T00:00:00Z",
      "lines" => [
        %{
          "line_key" => "document-review-line-1",
          "description" => "Service",
          "amount" => "10.00",
          "account_id" => account_id
        }
      ]
    }
  end

  defp approval_state(tenant_id, task_id) do
    Repo.with_tenant(tenant_id, fn ->
      resources = [
        Attachment,
        Expense,
        Invoice,
        CanonicalVersion,
        CanonicalMutation,
        LedgerMutationGroup,
        DocumentLine,
        PolicyRun,
        JournalEntry,
        JournalEntryLine,
        WorkflowExecution
      ]

      counts =
        Map.new(resources, fn resource ->
          {resource,
           resource
           |> where([row], row.tenant_id == ^tenant_id)
           |> Repo.aggregate(:count, :id)}
        end)

      job_count =
        Oban.Job
        |> where([job], fragment("?->>'tenant_id' = ?", job.args, ^tenant_id))
        |> Repo.aggregate(:count, :id)

      task =
        Task
        |> where([row], row.tenant_id == ^tenant_id and row.id == ^task_id)
        |> Repo.one!()
        |> Map.take([:status, :resolution_type, :resolved_by_id, :resolution_notes, :metadata])

      %{counts: counts, job_count: job_count, task: task}
    end)
  end

  defp assert_rejected_unchanged(tenant_id, task_id, approval_fun) do
    before = approval_state(tenant_id, task_id)
    assert {:error, _reason} = approval_fun.()
    assert approval_state(tenant_id, task_id) == before
  end

  defp source_attachments(tenant_id, record_id) do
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
