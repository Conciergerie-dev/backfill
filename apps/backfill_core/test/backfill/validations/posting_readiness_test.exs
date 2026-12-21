# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Validations.PostingReadinessTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Finance
  alias Backfill.Domains.Procurement
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  describe "expense approval" do
    test "approves when all slots are configured" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("50.00")},
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      assert {:ok, approved} =
               Finance.approve_expense(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end

    test "rejects when required slots are missing" do
      tenant = TenantsFixtures.tenant_fixture()
      Backfill.Repo.put_tenant(tenant.id)

      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("50.00")},
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      assert {:error, error} =
               Finance.approve_expense(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "Cannot post: missing account"
    end

    test "skips expense slot check when expense_account_id is set" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      # Remove the expense slot account to simulate partial config
      remove_slot_account(tenant.id, "expense")

      account_id = get_slot_account_id(tenant.id, "cash")

      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("50.00"),
            expense_account_id: account_id
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      assert {:ok, approved} =
               Finance.approve_expense(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end

    test "skips cash slot check when payment_account_id is set" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      # Remove the cash slot account to simulate partial config
      remove_slot_account(tenant.id, "cash")

      account_id = get_slot_account_id(tenant.id, "expense")

      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("50.00"),
            payment_account_id: account_id
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      assert {:ok, approved} =
               Finance.approve_expense(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end

    test "fails when expense slot missing and no expense_account_id" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "expense")

      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("50.00")},
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      assert {:error, error} =
               Finance.approve_expense(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'expense'"
    end
  end

  describe "invoice approval" do
    test "approves when all slots are configured" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      {:ok, invoice} =
        create_canonical_invoice(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "inv-#{System.unique_integer([:positive])}",
            document_type: "finance.invoice",
            currency: "USD",
            total_amount: Decimal.new("100.00")
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_invoice(invoice, tenant: tenant.id)

      assert {:ok, approved} =
               Finance.approve_invoice(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end

    test "rejects when ar slot is missing" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "ar")

      {:ok, invoice} =
        create_canonical_invoice(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "inv-#{System.unique_integer([:positive])}",
            document_type: "finance.invoice",
            currency: "USD",
            total_amount: Decimal.new("100.00")
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_invoice(invoice, tenant: tenant.id)

      assert {:error, error} =
               Finance.approve_invoice(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'ar'"
    end

    test "rejects when revenue slot is missing" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "revenue")

      {:ok, invoice} =
        create_canonical_invoice(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "inv-#{System.unique_integer([:positive])}",
            document_type: "finance.invoice",
            currency: "USD",
            total_amount: Decimal.new("100.00")
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_invoice(invoice, tenant: tenant.id)

      assert {:error, error} =
               Finance.approve_invoice(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'revenue'"
    end
  end

  describe "vendor bill approval" do
    test "approves when all slots are configured" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      {:ok, bill} =
        create_canonical_vendor_bill(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "bill-#{System.unique_integer([:positive])}",
            vendor_id: "vendor-1",
            currency: "USD",
            total_amount: Decimal.new("200.00")
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Procurement.submit_vendor_bill(bill, tenant: tenant.id)

      assert {:ok, approved} =
               Procurement.approve_vendor_bill(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end

    test "rejects when ap slot is missing" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "ap")

      {:ok, bill} =
        create_canonical_vendor_bill(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "bill-#{System.unique_integer([:positive])}",
            vendor_id: "vendor-1",
            currency: "USD",
            total_amount: Decimal.new("200.00")
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Procurement.submit_vendor_bill(bill, tenant: tenant.id)

      assert {:error, error} =
               Procurement.approve_vendor_bill(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'ap'"
    end
  end

  describe "vendor bill approval with VAT" do
    test "rejects while the company has not chosen its VAT deduction" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

      assert {:error, error} = approve_bill_with_tax(tenant, "4.32")
      assert Exception.message(error) =~ "Choose whether this company deducts VAT"
    end

    test "requires the tax_recoverable account when the company deducts VAT" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      set_vat(tenant.id, %{"deduction" => "full"})

      assert {:error, error} = approve_bill_with_tax(tenant, "4.32")
      assert Exception.message(error) =~ "missing account for 'tax_recoverable'"
    end

    test "approves when the company does not deduct VAT" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      set_vat(tenant.id, %{"deduction" => "none"})

      assert {:ok, approved} = approve_bill_with_tax(tenant, "4.32")
      assert approved.approval_status == :approved
    end

    test "approves a bill without VAT while the setting is unset" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

      assert {:ok, approved} = approve_bill_with_tax(tenant, "0")
      assert approved.approval_status == :approved
    end

    test "skips expense and tax_recoverable slots when bill lines are TTC with explicit account_id" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)
      set_vat(tenant.id, %{"deduction" => "full"})

      expense_acc_id = get_slot_account_id(tenant.id, "expense")
      remove_slot_account(tenant.id, "expense")

      {:ok, bill} =
        create_canonical_vendor_bill(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "bill-ttc-#{System.unique_integer([:positive])}",
            vendor_id: "vendor-1",
            currency: "EUR",
            total_amount: Decimal.new("120.00"),
            tax_amount: Decimal.new("20.00")
          },
          tenant: tenant.id
        )

      insert_latest_version!(tenant.id, bill.id, "finance.vendor_bill", [
        %{"description" => "TTC line", "amount" => "120.00", "account_id" => expense_acc_id}
      ])

      {:ok, submitted} = Procurement.submit_vendor_bill(bill, tenant: tenant.id)

      assert {:ok, approved} =
               Procurement.approve_vendor_bill(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end
  end

  describe "sales receipt approval" do
    test "approves when all slots are configured" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      {:ok, receipt} =
        create_sales_receipt(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "sr-#{System.unique_integer([:positive])}",
            document_type: "finance.sales_receipt",
            currency: "USD",
            total_amount: Decimal.new("75.00")
          },
          tenant: tenant.id
        )

      assert {:ok, approved} =
               Finance.approve_sales_receipt(receipt, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end

    test "rejects when cash slot is missing" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "cash")

      {:ok, receipt} =
        create_sales_receipt(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "sr-#{System.unique_integer([:positive])}",
            document_type: "finance.sales_receipt",
            currency: "USD",
            total_amount: Decimal.new("75.00")
          },
          tenant: tenant.id
        )

      assert {:error, error} =
               Finance.approve_sales_receipt(receipt, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'cash'"
    end
  end

  describe "credit memo approval" do
    test "approves when all slots are configured" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      {:ok, memo} =
        create_canonical_credit_memo(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "cm-#{System.unique_integer([:positive])}",
            currency: "USD",
            total_amount: Decimal.new("150.00"),
            status: "draft"
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Procurement.submit_credit_memo(memo, tenant: tenant.id)

      assert {:ok, approved} =
               Procurement.approve_credit_memo(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end

    test "rejects when ar slot is missing" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "ar")

      {:ok, memo} =
        create_canonical_credit_memo(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "cm-#{System.unique_integer([:positive])}",
            currency: "USD",
            total_amount: Decimal.new("150.00"),
            status: "draft"
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Procurement.submit_credit_memo(memo, tenant: tenant.id)

      assert {:error, error} =
               Procurement.approve_credit_memo(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'ar'"
    end

    test "rejects when revenue slot is missing" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "revenue")

      {:ok, memo} =
        create_canonical_credit_memo(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "cm-#{System.unique_integer([:positive])}",
            currency: "USD",
            total_amount: Decimal.new("150.00"),
            status: "draft"
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Procurement.submit_credit_memo(memo, tenant: tenant.id)

      assert {:error, error} =
               Procurement.approve_credit_memo(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'revenue'"
    end
  end

  describe "vendor credit approval" do
    test "approves when all slots are configured" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      {:ok, credit} =
        create_vendor_credit(
          %{
            tenant_id: tenant.id,
            currency: "USD",
            total_amount: Decimal.new("150.00")
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Procurement.submit_vendor_credit(credit, tenant: tenant.id)

      assert {:ok, approved} =
               Procurement.approve_vendor_credit(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end

    test "rejects when ap slot is missing" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "ap")

      {:ok, credit} =
        create_vendor_credit(
          %{
            tenant_id: tenant.id,
            currency: "USD",
            total_amount: Decimal.new("150.00")
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Procurement.submit_vendor_credit(credit, tenant: tenant.id)

      assert {:error, error} =
               Procurement.approve_vendor_credit(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'ap'"
    end

    test "rejects when expense slot is missing" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      remove_slot_account(tenant.id, "expense")

      {:ok, credit} =
        create_vendor_credit(
          %{
            tenant_id: tenant.id,
            currency: "USD",
            total_amount: Decimal.new("150.00")
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Procurement.submit_vendor_credit(credit, tenant: tenant.id)

      assert {:error, error} =
               Procurement.approve_vendor_credit(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "'expense'"
    end

    test "aligns vendor_credit with canonical lines (requires VAT on tax line and skips expense slot when explicit)" do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      Backfill.Repo.put_tenant(tenant.id)

      expense_acc_id = get_slot_account_id(tenant.id, "expense")
      remove_slot_account(tenant.id, "expense")

      {:ok, credit} =
        create_vendor_credit(
          %{
            tenant_id: tenant.id,
            currency: "EUR",
            total_amount: Decimal.new("120.00"),
            tax_amount: Decimal.new("0.00")
          },
          tenant: tenant.id
        )

      insert_latest_version!(tenant.id, credit.id, "finance.vendor_credit", [
        %{"description" => "Credit HT", "amount" => "100.00", "account_id" => expense_acc_id},
        %{"line_type" => "tax", "description" => "TVA 20%", "amount" => "20.00"}
      ])

      {:ok, submitted} = Procurement.submit_vendor_credit(credit, tenant: tenant.id)

      # VAT setting unset -> rejected because canonical lines carry a tax line
      assert {:error, unset_err} =
               Procurement.approve_vendor_credit(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert Exception.message(unset_err) =~ "Choose whether this company deducts VAT"

      # With deduction = none and explicit account_id, succeeds without expense or 44566 slot
      set_vat(tenant.id, %{"deduction" => "none"})

      assert {:ok, approved} =
               Procurement.approve_vendor_credit(submitted, %{approved_by: "test@example.com"},
                 tenant: tenant.id
               )

      assert approved.approval_status == :approved
    end
  end

  # Helpers

  defp insert_latest_version!(tenant_id, doc_id, doc_type, lines) do
    payload = %{"document_date" => "2026-12-01", "currency" => "EUR", "lines" => lines}
    hash = :crypto.hash(:sha256, Jason.encode!(payload)) |> Base.encode16(case: :lower)

    CanonicalVersion
    |> Ash.Changeset.for_create(
      :create_from_canonical,
      %{
        tenant_id: tenant_id,
        document_id: doc_id,
        document_type: doc_type,
        canonical: payload,
        payload_map: payload,
        payload_hash: hash
      },
      tenant: tenant_id,
      authorize?: false
    )
    |> Ash.create!(tenant: tenant_id, authorize?: false)
  end

  defp approve_bill_with_tax(tenant, tax) do
    Backfill.Repo.put_tenant(tenant.id)

    {:ok, bill} =
      create_canonical_vendor_bill(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "bill-#{System.unique_integer([:positive])}",
          vendor_id: "vendor-1",
          currency: "EUR",
          total_amount: Decimal.new("25.92"),
          tax_amount: Decimal.new(tax)
        },
        tenant: tenant.id
      )

    {:ok, submitted} = Procurement.submit_vendor_bill(bill, tenant: tenant.id)

    Procurement.approve_vendor_bill(submitted, %{approved_by: "test@example.com"},
      tenant: tenant.id
    )
  end

  defp set_vat(tenant_id, settings) do
    Backfill.Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
      settings,
      Ecto.UUID.dump!(tenant_id)
    ])
  end

  defp remove_slot_account(tenant_id, slot) do
    alias Backfill.Resources.Finance.Account
    require Ash.Query

    Account
    |> Ash.Query.for_read(:with_slots, %{}, tenant: tenant_id)
    |> Ash.Query.filter(slot == ^slot)
    |> Ash.read!(tenant: tenant_id)
    |> Enum.each(fn account ->
      account
      |> Ash.Changeset.for_update(:update, %{slot: nil}, tenant: tenant_id)
      |> Ash.update!(tenant: tenant_id)
    end)
  end

  defp get_slot_account_id(tenant_id, slot) do
    alias Backfill.Resources.Finance.Account
    require Ash.Query

    Account
    |> Ash.Query.for_read(:with_slots, %{}, tenant: tenant_id)
    |> Ash.Query.filter(slot == ^slot)
    |> Ash.read_one!(tenant: tenant_id)
    |> Map.get(:id)
  end
end
