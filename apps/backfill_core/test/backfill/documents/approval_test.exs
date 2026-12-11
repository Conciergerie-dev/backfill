# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.ApprovalTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.ApiClientsFixtures
  import Backfill.DocumentReviewFixtures
  import Ecto.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Documents.{Approval, Status}
  alias Backfill.Domains.{Inbox, Procurement}
  alias Backfill.Inbox.DocumentApproval
  alias Backfill.Resources.{Attachment, CanonicalVersion}
  alias Backfill.Resources.Finance.{Account, Vendor, VendorBill}
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true, name: "Conciergerie Dev"})
    client = api_client_fixture(%{tenant: tenant, scopes: ["documents:write"]})
    %{tenant: tenant, client: client}
  end

  defp actor(client) do
    Actor.for_api_client(client.tenant,
      scopes: client.scopes,
      api_client_id: client.id,
      api_client_name: client.name
    )
  end

  defp request(client, suffix \\ "1") do
    %{
      request_id: "api-request-#{suffix}",
      session_digest: :crypto.hash(:sha256, client.id) |> Base.encode16(case: :lower)
    }
  end

  defp approve(context, upload, opts \\ []) do
    client = Keyword.get(opts, :client, context.client)
    Approval.approve(context.tenant, upload, actor(client), request(client))
  end

  defp invoice(overrides \\ %{}) do
    Map.merge(
      %{
        "document_type" => "invoice",
        "vendor_name" => "OVH",
        "customer_name" => "Conciergerie Dev",
        "invoice_number" => "F-2026-77",
        "invoice_date" => "2026-12-01",
        "due_date" => "2026-12-31",
        "currency" => "EUR",
        "total_amount" => 24.0
      },
      overrides
    )
  end

  defp receipt(overrides \\ %{}) do
    Map.merge(
      %{
        "document_type" => "receipt",
        "merchant_name" => "OVH",
        "receipt_date" => "2026-12-01",
        "currency" => "EUR",
        "receipt_total" => 24.0,
        "payment_method" => "credit"
      },
      overrides
    )
  end

  defp bill!(context, id),
    do: Procurement.get_canonical_vendor_bill!(id, tenant: context.tenant.id)

  defp proof(context, id) do
    version =
      TenantRecords.all(
        context.tenant.id,
        from(row in CanonicalVersion, where: row.document_id == ^id and row.latest == true)
      )
      |> List.first()

    {bill!(context, id).metadata["proof"], get_in(version.payload, ["metadata", "proof"])}
  end

  defp document_proof(context, upload), do: Status.for_upload(context.tenant, upload).proof

  defp line_account(context, id) do
    TenantRecords.all(
      context.tenant.id,
      from(row in CanonicalVersion, where: row.document_id == ^id and row.latest == true)
    )
    |> List.first()
    |> then(&get_in(&1.payload, ["lines", Access.at(0), "account_id"]))
  end

  defp attachments(context, record_id) do
    TenantRecords.all(
      context.tenant.id,
      from(row in Attachment,
        where: row.tenant_id == ^context.tenant.id and row.record_id == ^record_id
      )
    )
  end

  defp set_vat(tenant_id, settings) do
    Backfill.Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      settings,
      Ecto.UUID.dump!(tenant_id)
    ])
  end

  defp create_account!(tenant, code, name) do
    {:ok, _account} =
      Backfill.Domains.Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "test:#{code}",
          code: code,
          name: name,
          type: "asset",
          sub_type: "other_current_asset",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )
  end

  defp account_by_slot!(tenant, slot) do
    Account
    |> Ash.Query.for_read(:by_slot, %{slot: slot})
    |> Ash.read_one!(tenant: tenant.id)
  end

  # A bill approved in the inbox by a person: no duplicate detection on that path.
  defp human_bill!(context, bill_date, total, account_id) do
    {task, _upload} = document_task!(context.tenant, invoice())

    {user, _tenant, tenant_user} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: context.tenant})

    {:ok, result} =
      DocumentApproval.approve(
        context.tenant,
        task.id,
        :vendor_bill,
        %{
          "vendor_name" => "OVH",
          "currency" => "EUR",
          "total_amount" => total,
          "bill_date" => bill_date,
          "lines" => [
            %{
              "line_key" => "l1",
              "description" => "OVH",
              "amount" => total,
              "account_id" => account_id
            }
          ]
        },
        Actor.new(user, context.tenant, tenant_user),
        %{request_id: "human-#{task.id}", session_digest: String.duplicate("c", 64)}
      )

    result.document_id
  end

  defp task_status(context, task), do: Inbox.get_task!(task.id, tenant: context.tenant.id).status

  describe "approving as extracted" do
    test "a purchase invoice becomes a draft vendor bill marked proof invoice", context do
      {task, upload} = document_task!(context.tenant, invoice())

      assert {:ok, %{record_type: "vendor_bill", record_id: id, merged: false}} =
               approve(context, upload)

      bill = bill!(context, id)
      assert bill.approval_status == :draft
      assert Decimal.equal?(bill.total_amount, Decimal.new("24.00"))
      assert Decimal.equal?(bill.subtotal, Decimal.new("24.00"))
      assert bill.currency == "EUR"
      assert bill.bill_date == ~D[2026-12-01]
      assert bill.due_date == ~D[2026-12-31]
      assert bill.document_number == "F-2026-77"
      assert proof(context, id) == {"invoice", "invoice"}
      assert document_proof(context, upload) == "invoice"
      assert line_account(context, id) == account_by_slot!(context.tenant, "expense").id

      [%Vendor{id: vendor_id}] =
        TenantRecords.all(context.tenant.id, from(row in Vendor, where: row.name == "OVH"))

      assert bill.vendor_id == vendor_id
      assert [%Attachment{record_type: "vendor_bill"}] = attachments(context, id)

      task = Inbox.get_task!(task.id, tenant: context.tenant.id)
      assert task.status == :resolved
      assert is_nil(task.resolved_by_id)
      assert task.metadata["document_approval_completion"]["state"]["document_id"] == id

      assert %{"api_client_id" => client_id, "api_client_name" => "Test Client"} =
               task.metadata["api_approval"]

      assert client_id == context.client.id
      assert task.resolution_notes =~ "api-client:#{context.client.id}"
    end

    test "a receipt becomes a vendor bill marked proof receipt", context do
      {_task, upload} = document_task!(context.tenant, receipt())

      assert {:ok, %{record_id: id, merged: false}} = approve(context, upload)

      bill = bill!(context, id)
      assert Decimal.equal?(bill.total_amount, Decimal.new("24.00"))
      assert bill.bill_date == ~D[2026-12-01]
      assert bill.due_date == ~D[2026-12-01]
      assert bill.approval_status == :draft
      assert proof(context, id) == {"receipt", "receipt"}
      assert document_proof(context, upload) == "receipt"
    end

    test "retrying with the same key returns the same bill", context do
      {_task, upload} = document_task!(context.tenant, invoice())

      assert {:ok, %{record_id: id}} = approve(context, upload)
      assert {:ok, %{record_id: ^id, merged: false}} = approve(context, upload)
      assert TenantRecords.count(context.tenant.id, VendorBill) == 1
      assert length(attachments(context, id)) == 1
    end

    test "another key finds the document already approved", context do
      {_task, upload} = document_task!(context.tenant, invoice())
      other = api_client_fixture(%{tenant: context.tenant, scopes: ["documents:write"]})

      assert {:ok, _} = approve(context, upload)

      assert {:error, {:not_awaiting_review, "approved"}} =
               approve(context, upload, client: other)
    end
  end

  describe "documents that cannot be approved" do
    test "a sale invoice, a quote and a bank statement are not supported", context do
      for extracted <- [
            invoice(%{"vendor_name" => "Conciergerie Dev", "customer_name" => "Client X"}),
            %{"document_type" => "quote", "vendor_name" => "OVH", "total_amount" => 10.0},
            %{"document_type" => "bank_statement", "transactions" => []}
          ] do
        {task, upload} = document_task!(context.tenant, extracted)

        assert {:error, :document_type_not_supported} = approve(context, upload)
        assert task_status(context, task) == :open
        assert document_proof(context, upload) == nil
      end

      assert TenantRecords.count(context.tenant.id, VendorBill) == 0
    end

    test "a dismissed document is not awaiting review", context do
      {task, upload} = document_task!(context.tenant, invoice())

      {:ok, _} =
        Inbox.dismiss_task(task, %{resolution_notes: "no"},
          tenant: context.tenant.id,
          authorize?: false
        )

      assert {:error, {:not_awaiting_review, "dismissed"}} = approve(context, upload)
    end

    test "a key without documents:write, of another company or revoked is refused", context do
      {task, upload} = document_task!(context.tenant, invoice())

      reader = api_client_fixture(%{tenant: context.tenant, scopes: ["finance:read"]})
      foreign = api_client_fixture(%{scopes: ["documents:write"]})

      revoked =
        api_client_fixture(%{
          tenant: context.tenant,
          scopes: ["documents:write"],
          revoked_at: DateTime.utc_now()
        })

      assert {:error, :forbidden} = approve(context, upload, client: reader)

      assert {:error, :forbidden} =
               Approval.approve(context.tenant, upload, actor(foreign), request(foreign))

      assert {:error, :forbidden} = approve(context, upload, client: revoked)
      assert task_status(context, task) == :open
    end
  end

  describe "expense account" do
    test "the line account of the vendor's latest bill comes first", context do
      cogs = account_by_slot!(context.tenant, "cogs")
      human_bill!(context, "2026-10-01", "99.00", cogs.id)

      {_task, upload} = document_task!(context.tenant, invoice())
      assert {:ok, %{record_id: id}} = approve(context, upload)
      assert line_account(context, id) == cogs.id
    end

    test "without a previous bill nor an expense account the document stays in the inbox" do
      tenant = TenantsFixtures.tenant_fixture(%{name: "Sans Plan"})
      client = api_client_fixture(%{tenant: tenant, scopes: ["documents:write"]})
      {task, upload} = document_task!(tenant, invoice(%{"customer_name" => "Sans Plan"}))

      assert {:error, :no_expense_account} =
               Approval.approve(tenant, upload, actor(client), request(client))

      assert Inbox.get_task!(task.id, tenant: tenant.id).status == :open
      assert TenantRecords.count(tenant.id, VendorBill) == 0
    end
  end

  describe "receipt and invoice of the same purchase" do
    test "a receipt after its invoice is attached to the invoice's bill", context do
      {_task, invoice_upload} = document_task!(context.tenant, invoice())
      {:ok, %{record_id: bill_id}} = approve(context, invoice_upload)

      {task, receipt_upload} =
        document_task!(context.tenant, receipt(%{"receipt_date" => "2026-12-04"}))

      assert {:ok, %{record_id: ^bill_id, merged: true}} = approve(context, receipt_upload)
      assert TenantRecords.count(context.tenant.id, VendorBill) == 1
      assert length(attachments(context, bill_id)) == 2
      assert proof(context, bill_id) == {"invoice", "invoice"}
      assert document_proof(context, receipt_upload) == "receipt"

      task = Inbox.get_task!(task.id, tenant: context.tenant.id)
      assert task.status == :resolved
      assert task.metadata["document_approval_completion"]["state"]["document_id"] == bill_id
      assert {:ok, %{record_id: ^bill_id, merged: true}} = approve(context, receipt_upload)
    end

    test "an invoice after its receipt is attached and the bill becomes proof invoice", context do
      {_task, receipt_upload} = document_task!(context.tenant, receipt())
      {:ok, %{record_id: bill_id}} = approve(context, receipt_upload)

      {_task, invoice_upload} =
        document_task!(context.tenant, invoice(%{"invoice_date" => "2026-11-24"}))

      assert {:ok, %{record_id: ^bill_id, merged: true}} = approve(context, invoice_upload)
      assert TenantRecords.count(context.tenant.id, VendorBill) == 1
      assert length(attachments(context, bill_id)) == 2
      assert proof(context, bill_id) == {"invoice", "invoice"}
      assert document_proof(context, invoice_upload) == "invoice"
      assert document_proof(context, receipt_upload) == "receipt"
    end

    test "a second invoice for the same purchase is a probable duplicate", context do
      {_task, first} = document_task!(context.tenant, invoice())
      {:ok, _} = approve(context, first)

      {task, second} = document_task!(context.tenant, invoice(%{"invoice_number" => "F-2026-78"}))

      assert {:error, :probable_duplicate} = approve(context, second)
      assert task_status(context, task) == :open
      assert TenantRecords.count(context.tenant.id, VendorBill) == 1
    end

    test "two matching bills make the receipt a probable duplicate", context do
      expense = account_by_slot!(context.tenant, "expense")
      human_bill!(context, "2026-12-01", "24.00", expense.id)
      human_bill!(context, "2026-12-03", "24.00", expense.id)

      {task, upload} = document_task!(context.tenant, receipt(%{"receipt_date" => "2026-12-02"}))
      assert {:error, :probable_duplicate} = approve(context, upload)
      assert task_status(context, task) == :open
      assert TenantRecords.count(context.tenant.id, VendorBill) == 2
    end

    test "seven days apart still matches, eight days does not", context do
      {_task, first} = document_task!(context.tenant, invoice())
      {:ok, %{record_id: bill_id}} = approve(context, first)

      {_task, eight} = document_task!(context.tenant, receipt(%{"receipt_date" => "2026-12-09"}))
      assert {:ok, %{record_id: other_id, merged: false}} = approve(context, eight)
      refute other_id == bill_id

      {_task, seven} = document_task!(context.tenant, receipt(%{"receipt_date" => "2026-11-24"}))
      assert {:ok, %{record_id: ^bill_id, merged: true}} = approve(context, seven)
    end

    test "another currency is not the same purchase", context do
      {_task, first} = document_task!(context.tenant, invoice())
      {:ok, %{record_id: bill_id}} = approve(context, first)

      {_task, usd} = document_task!(context.tenant, receipt(%{"currency" => "USD"}))
      assert {:ok, %{record_id: other_id, merged: false}} = approve(context, usd)
      refute other_id == bill_id
    end
  end

  describe "vat lines" do
    defp latest_lines(context, id) do
      TenantRecords.all(
        context.tenant.id,
        from(row in CanonicalVersion, where: row.document_id == ^id and row.latest == true)
      )
      |> List.first()
      |> then(& &1.payload["lines"])
    end

    defp two_rates(overrides \\ %{}) do
      invoice(
        Map.merge(
          %{
            "vendor_name" => "Le Bistrot",
            "total_amount" => 32.5,
            "subtotal" => 28.18,
            "tax_amount" => 4.32,
            "tax_breakdown" => [
              %{"rate" => 10, "taxable_amount" => 18.18, "tax_amount" => 1.82},
              %{"rate" => 20, "taxable_amount" => 10.0, "tax_amount" => 2.5}
            ],
            "vat_mention" => "none"
          },
          overrides
        )
      )
    end

    test "an invoice with two vat rates becomes charge lines at HT and tax lines", context do
      {_task, upload} = document_task!(context.tenant, two_rates())

      assert {:ok, %{record_id: id}} = approve(context, upload)

      bill = bill!(context, id)
      assert Decimal.equal?(bill.subtotal, Decimal.new("28.18"))
      assert Decimal.equal?(bill.tax_amount, Decimal.new("4.32"))
      assert Decimal.equal?(bill.total_amount, Decimal.new("32.50"))
      assert bill.metadata["vat_to_check"] == false

      lines = latest_lines(context, id)
      assert length(lines) == 4
      {taxes, charges} = Enum.split_with(lines, &(&1["line_type"] == "tax"))

      assert taxes
             |> Enum.map(&Decimal.new(to_string(&1["tax_rate"])))
             |> Enum.map(&Decimal.to_integer(Decimal.round(&1))) ==
               [10, 20]

      expense = account_by_slot!(context.tenant, "expense").id
      assert Enum.all?(charges, &(&1["account_id"] == expense))
      assert Enum.all?(taxes, &is_nil(&1["account_id"]))
    end

    test "a reverse charge invoice has one line at the total and no tax line", context do
      {_task, upload} =
        document_task!(context.tenant, invoice(%{"vat_mention" => "reverse_charge"}))

      assert {:ok, %{record_id: id}} = approve(context, upload)

      assert bill!(context, id).metadata["vat_mention"] == "reverse_charge"
      assert [line] = latest_lines(context, id)
      assert line["tax_status"] == "reverse_charge"
    end

    test "an incoherent extraction is approved at the total and marked vat_to_check", context do
      {_task, upload} = document_task!(context.tenant, two_rates(%{"total_amount" => 33.0}))

      assert {:ok, %{record_id: id}} = approve(context, upload)

      assert bill!(context, id).metadata["vat_to_check"] == true
      assert [line] = latest_lines(context, id)
      assert Decimal.equal?(Decimal.new(to_string(line["amount"])), Decimal.new("33.00"))
    end

    test "the vat allocation follows the vendor's latest bill, else shared", context do
      {_task, first} = document_task!(context.tenant, invoice())
      {:ok, %{record_id: first_id}} = approve(context, first)
      assert bill!(context, first_id).metadata["vat_allocation"] == "shared"

      Backfill.Repo.with_tenant(context.tenant.id, fn ->
        Backfill.Repo.update_all(from(bill in VendorBill, where: bill.id == ^first_id),
          set: [metadata: %{"proof" => "invoice", "vat_allocation" => "taxed"}]
        )
      end)

      {_task, second} =
        document_task!(
          context.tenant,
          invoice(%{"invoice_number" => "F-2", "total_amount" => 50.0})
        )

      {:ok, %{record_id: second_id}} = approve(context, second)
      assert bill!(context, second_id).metadata["vat_allocation"] == "taxed"
    end

    test "a receipt with vat after its invoice still joins the invoice's bill", context do
      {_task, invoice_upload} =
        document_task!(context.tenant, invoice(%{"total_amount" => 120.0}))

      {:ok, %{record_id: bill_id}} = approve(context, invoice_upload)

      {_task, receipt_upload} =
        document_task!(
          context.tenant,
          receipt(%{"receipt_total" => 120.0, "subtotal" => 100.0, "tax_amount" => 20.0})
        )

      assert {:ok, %{record_id: ^bill_id, merged: true}} = approve(context, receipt_upload)
      assert TenantRecords.count(context.tenant.id, VendorBill) == 1
    end

    test "a first purchase with VAT creates and assigns 44566", context do
      set_vat(context.tenant.id, %{"deduction" => "full"})
      {_task, upload} = document_task!(context.tenant, two_rates())

      assert {:ok, %{record_id: _id}} = approve(context, upload)

      account = account_by_slot!(context.tenant, "tax_recoverable")
      assert account.code == "44566"
      assert account.name == "TVA déductible sur autres biens et services"
    end

    test "no account is created while the deduction is not set", context do
      {_task, upload} = document_task!(context.tenant, two_rates())

      assert {:ok, %{record_id: id}} = approve(context, upload)

      assert bill!(context, id).approval_status == :draft
      assert account_by_slot!(context.tenant, "tax_recoverable") == nil
    end

    test "a 44566 conflict does not block the approval", context do
      set_vat(context.tenant.id, %{"deduction" => "full"})
      create_account!(context.tenant, "44566", "Autre nom")
      {_task, upload} = document_task!(context.tenant, two_rates())

      assert {:ok, %{record_id: _id}} = approve(context, upload)
      assert account_by_slot!(context.tenant, "tax_recoverable") == nil
    end
  end
end
