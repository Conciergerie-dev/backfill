# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.FinanceTest do
  @moduledoc """
  Tests for the Domains.Finance code interface.

  These tests verify the domain API functions work correctly and pass
  tenant context properly to the underlying Ash actions.
  """
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Banking
  alias Backfill.Domains.Finance
  alias Backfill.Domains.Ledger
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    Backfill.Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  describe "journal entry functions" do
    test "create_journal_entry/2 creates entry via domain API", %{tenant: tenant} do
      result =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "DOMAIN-JE-001",
            memo: "Created via domain API"
          },
          tenant: tenant.id
        )

      assert {:ok, entry} = result
      assert entry.entry_number == "DOMAIN-JE-001"
    end

    test "list_journal_entries/1 returns entries for tenant", %{tenant: tenant} do
      {:ok, _} =
        Ledger.create_journal_entry(
          %{tenant_id: tenant.id, entry_date: Date.utc_today(), entry_number: "LIST-001"},
          tenant: tenant.id
        )

      {:ok, entries} = Ledger.list_journal_entries(tenant: tenant.id)

      assert is_list(entries)
      assert Enum.any?(entries, &(&1.entry_number == "LIST-001"))
    end

    test "read_one_journal_entry/2 fetches by ID", %{tenant: tenant} do
      {:ok, created} =
        Ledger.create_journal_entry(
          %{tenant_id: tenant.id, entry_date: Date.utc_today(), entry_number: "READ-001"},
          tenant: tenant.id
        )

      {:ok, found} = Ledger.read_one_journal_entry(created.id, tenant: tenant.id)

      assert found.id == created.id
    end

    test "post_journal_entry/2 posts an entry", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{tenant_id: tenant.id, entry_date: Date.utc_today(), entry_number: "POST-001"},
          tenant: tenant.id
        )

      {:ok, posted} = Ledger.post_journal_entry(entry, tenant: tenant.id)

      assert posted.status == :posted
      assert not is_nil(posted.posted_at)
    end
  end

  describe "account functions" do
    test "create_canonical_account/2 creates account via domain API", %{tenant: tenant} do
      result =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "domain-test-001",
            name: "Domain Test Account",
            code: "9999",
            type: "asset"
          },
          tenant: tenant.id
        )

      assert {:ok, account} = result
      assert account.name == "Domain Test Account"
    end

    test "list_canonical_accounts/1 returns accounts for tenant", %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)

      # Should have accounts from the default chart
      assert is_list(accounts)
      assert length(accounts) > 0
    end

    test "list_accounts_by_type/2 filters by type", %{tenant: tenant} do
      {:ok, assets} = Ledger.list_accounts_by_type("asset", tenant: tenant.id)

      assert is_list(assets)
      assert Enum.all?(assets, &(&1.type == "asset"))
    end

    test "list_accounts_by_source/2 filters by source system", %{tenant: tenant} do
      # Create an account with specific source
      {:ok, _} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            source_system: "netsuite",
            source_id: "ns-001",
            name: "NetSuite Account",
            code: "NS001"
          },
          tenant: tenant.id
        )

      {:ok, netsuite_accounts} = Ledger.list_accounts_by_source("netsuite", tenant: tenant.id)

      assert length(netsuite_accounts) == 1
      assert hd(netsuite_accounts).source_system == "netsuite"
    end
  end

  describe "customer functions" do
    test "create_canonical_customer/2 creates customer", %{tenant: tenant} do
      # create_canonical_customer uses the :ingest action which takes tenant_id and canonical map
      result =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "manual",
              "source_id" => "cust-001",
              "name" => "Test Customer",
              "email" => "test@example.com"
            }
          },
          tenant: tenant.id
        )

      assert {:ok, customer} = result
      assert customer.name == "Test Customer"
    end

    test "list_canonical_customers/1 returns customers", %{tenant: tenant} do
      {:ok, _} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "manual",
              "source_id" => "cust-list-001",
              "name" => "List Customer"
            }
          },
          tenant: tenant.id
        )

      {:ok, customers} = Finance.list_canonical_customers(tenant: tenant.id)

      assert is_list(customers)
      assert Enum.any?(customers, &(&1.name == "List Customer"))
    end
  end

  describe "invoice functions" do
    test "create_canonical_invoice/2 creates invoice", %{tenant: tenant} do
      # :create action requires document_type, currency, total_amount
      result =
        create_canonical_invoice(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "inv-001",
            document_type: "finance.invoice",
            approval_status: :approved,
            payment_status: :unpaid,
            currency: "USD",
            total_amount: Decimal.new("500.00"),
            document_date: Date.utc_today(),
            recorded_at: DateTime.utc_now()
          },
          tenant: tenant.id
        )

      assert {:ok, invoice} = result
      assert invoice.source_id == "inv-001"
      assert invoice.document_type == "finance.invoice"
    end

    test "list_canonical_invoices/1 returns invoices", %{tenant: tenant} do
      {:ok, _} =
        create_canonical_invoice(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "inv-list-001",
            document_type: "finance.invoice",
            approval_status: :approved,
            payment_status: :unpaid,
            currency: "USD",
            total_amount: Decimal.new("250.00"),
            document_date: Date.utc_today()
          },
          tenant: tenant.id
        )

      {:ok, invoices} = Finance.list_canonical_invoices(tenant: tenant.id)

      assert is_list(invoices)
    end
  end

  describe "payment functions" do
    test "create_canonical_payment/2 creates payment", %{tenant: tenant} do
      # create_canonical_payment uses :ingest action with tenant_id and canonical map
      result =
        create_canonical_payment(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "stripe",
              "source_id" => "pay-001",
              "amount" => "100.00",
              "currency" => "USD",
              "occurred_at" => DateTime.utc_now(),
              "status" => "completed"
            }
          },
          tenant: tenant.id
        )

      assert {:ok, payment} = result
      assert Decimal.equal?(payment.amount, Decimal.new("100.00"))
    end

    test "list_canonical_payments/1 returns payments", %{tenant: tenant} do
      {:ok, _} =
        create_canonical_payment(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "stripe",
              "source_id" => "pay-list-001",
              "amount" => "50.00",
              "currency" => "USD",
              "occurred_at" => DateTime.utc_now(),
              "status" => "completed"
            }
          },
          tenant: tenant.id
        )

      {:ok, payments} = Finance.list_canonical_payments(tenant: tenant.id)

      assert is_list(payments)
    end
  end

  describe "vendor functions" do
    test "create_canonical_vendor/2 creates vendor", %{tenant: tenant} do
      result =
        Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "vendor-001",
            name: "Test Vendor"
          },
          tenant: tenant.id
        )

      assert {:ok, vendor} = result
      assert vendor.name == "Test Vendor"
    end

    test "list_canonical_vendors/1 returns vendors", %{tenant: tenant} do
      {:ok, _} =
        Ledger.create_canonical_vendor(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "vendor-list-001",
            name: "List Vendor"
          },
          tenant: tenant.id
        )

      {:ok, vendors} = Ledger.list_canonical_vendors(tenant: tenant.id)

      assert is_list(vendors)
    end
  end

  describe "expense functions" do
    test "create_expense/2 creates expense", %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      expense_account = Enum.find(accounts, &(&1.slot == "expense"))

      # create_expense uses :create action - note expense_date not date
      result =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("75.00"),
            currency: "USD",
            expense_account_id: expense_account.id,
            description: "Test expense"
          },
          tenant: tenant.id
        )

      assert {:ok, expense} = result
      assert Decimal.equal?(expense.amount, Decimal.new("75.00"))
    end
  end

  describe "dimension functions" do
    test "create_dimension_definition/2 creates dimension", %{tenant: tenant} do
      result =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "project",
            label: "Project",
            description: "Project dimension for tracking"
          },
          tenant: tenant.id
        )

      assert {:ok, dim} = result
      assert dim.key == "project"
      assert dim.label == "Project"
    end

    test "list_dimension_definitions/1 returns dimensions", %{tenant: tenant} do
      {:ok, _} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "location",
            label: "Location"
          },
          tenant: tenant.id
        )

      {:ok, dimensions} = Ledger.list_dimension_definitions(tenant: tenant.id)

      assert is_list(dimensions)
      assert Enum.any?(dimensions, &(&1.key == "location"))
    end

    test "create_dimension_value/2 creates value for dimension", %{tenant: tenant} do
      {:ok, dim} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "dept", label: "Department"},
          tenant: tenant.id
        )

      result =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: dim.id,
            value: "engineering",
            label: "Engineering"
          },
          tenant: tenant.id
        )

      assert {:ok, value} = result
      assert value.value == "engineering"
    end
  end

  describe "bank account functions" do
    test "create_bank_account/2 creates bank account", %{tenant: tenant} do
      # :create action requires source_system, source_id, institution_name, name, account_type
      result =
        Banking.create_bank_account(
          %{
            tenant_id: tenant.id,
            source_system: "plaid",
            source_id: "bank-acct-001",
            institution_name: "First National Bank",
            name: "Business Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      assert {:ok, bank_account} = result
      assert bank_account.name == "Business Checking"
      assert bank_account.institution_name == "First National Bank"
    end

    test "list_bank_accounts/1 returns bank accounts", %{tenant: tenant} do
      {:ok, _} =
        Banking.create_bank_account(
          %{
            tenant_id: tenant.id,
            source_system: "plaid",
            source_id: "bank-acct-savings",
            institution_name: "Credit Union",
            name: "Savings Account",
            account_type: "savings",
            currency: "USD"
          },
          tenant: tenant.id
        )

      {:ok, bank_accounts} = Banking.list_bank_accounts(tenant: tenant.id)

      assert is_list(bank_accounts)
    end
  end

  describe "expense workflow functions" do
    setup %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      expense_account = Enum.find(accounts, &(&1.slot == "expense"))
      {:ok, expense_account: expense_account}
    end

    test "submit_expense/2 changes status to pending", %{tenant: tenant, expense_account: account} do
      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("50.00"),
            currency: "USD",
            expense_account_id: account.id
          },
          tenant: tenant.id
        )

      assert expense.approval_status == :draft

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      assert submitted.approval_status == :pending_approval
    end

    test "reject_expense/2 changes status to rejected", %{
      tenant: tenant,
      expense_account: account
    } do
      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("100.00"),
            currency: "USD",
            expense_account_id: account.id
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)
      {:ok, rejected} = Finance.reject_expense(submitted, tenant: tenant.id)

      assert rejected.approval_status == :rejected
    end

    test "list_expenses_by_status/2 filters by status", %{
      tenant: tenant,
      expense_account: account
    } do
      {:ok, expense1} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("10.00"),
            currency: "USD",
            expense_account_id: account.id
          },
          tenant: tenant.id
        )

      {:ok, _} = Finance.submit_expense(expense1, tenant: tenant.id)

      {:ok, pending} = Finance.list_expenses_by_status(:pending_approval, tenant: tenant.id)

      assert is_list(pending)
      assert Enum.all?(pending, &(&1.approval_status == :pending_approval))
    end
  end

  describe "customer search functions" do
    test "find_customer_by_email/2 finds customer by email", %{tenant: tenant} do
      {:ok, _} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "manual",
              "source_id" => "email-search-001",
              "name" => "Email Search Customer",
              "email" => "searchtest@example.com"
            }
          },
          tenant: tenant.id
        )

      {:ok, found} = Finance.find_customer_by_email("searchtest@example.com", tenant: tenant.id)

      assert length(found) == 1
      assert hd(found).email == "searchtest@example.com"
    end

    test "search_customers/2 searches by query", %{tenant: tenant} do
      {:ok, _} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "manual",
              "source_id" => "search-query-001",
              "name" => "Acme Corporation"
            }
          },
          tenant: tenant.id
        )

      {:ok, results} = Finance.search_customers("Acme", tenant: tenant.id)

      assert is_list(results)
      assert Enum.any?(results, &(&1.name =~ "Acme"))
    end
  end

  describe "get and update functions" do
    test "get_canonical_customer/2 fetches by ID", %{tenant: tenant} do
      {:ok, created} =
        Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "manual",
              "source_id" => "get-cust-001",
              "name" => "Get Test Customer"
            }
          },
          tenant: tenant.id
        )

      {:ok, found} = Finance.get_canonical_customer(created.id, tenant: tenant.id)

      assert found.id == created.id
      assert found.name == "Get Test Customer"
    end

    test "get_canonical_invoice/2 fetches by ID", %{tenant: tenant} do
      {:ok, created} =
        create_canonical_invoice(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "get-inv-001",
            document_type: "finance.invoice",
            approval_status: :draft,
            currency: "USD",
            total_amount: Decimal.new("100.00"),
            document_date: Date.utc_today()
          },
          tenant: tenant.id
        )

      {:ok, found} = Finance.get_canonical_invoice(created.id, tenant: tenant.id)

      assert found.id == created.id
    end

    test "get_expense/2 fetches by ID", %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      expense_account = Enum.find(accounts, &(&1.slot == "expense"))

      {:ok, created} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("30.00"),
            currency: "USD",
            expense_account_id: expense_account.id
          },
          tenant: tenant.id
        )

      {:ok, found} = Finance.get_expense(created.id, tenant: tenant.id)

      assert found.id == created.id
    end

    test "update_expense/3 updates expense", %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      expense_account = Enum.find(accounts, &(&1.slot == "expense"))

      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("40.00"),
            currency: "USD",
            expense_account_id: expense_account.id,
            description: "Original description"
          },
          tenant: tenant.id
        )

      {:ok, updated} =
        Finance.update_expense(
          expense,
          %{description: "Updated description"},
          tenant: tenant.id
        )

      assert updated.description == "Updated description"
    end

    test "get_bank_account/2 fetches by ID", %{tenant: tenant} do
      {:ok, created} =
        Banking.create_bank_account(
          %{
            tenant_id: tenant.id,
            source_system: "plaid",
            source_id: "get-bank-001",
            institution_name: "Test Bank",
            name: "Get Test Account",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      {:ok, found} = Banking.get_bank_account(created.id, tenant: tenant.id)

      assert found.id == created.id
      assert found.name == "Get Test Account"
    end
  end

  describe "tenant isolation" do
    test "entries from one tenant are not visible to another" do
      tenant1 = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      tenant2 = TenantsFixtures.tenant_fixture(%{with_default_chart: true})

      # Create entry in tenant1
      {:ok, _} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant1.id,
            entry_date: Date.utc_today(),
            entry_number: "TENANT1-001"
          },
          tenant: tenant1.id
        )

      # Query from tenant2 - should not see tenant1's entry
      {:ok, tenant2_entries} = Ledger.list_journal_entries(tenant: tenant2.id)

      refute Enum.any?(tenant2_entries, &(&1.entry_number == "TENANT1-001"))
    end

    test "accounts from one tenant are not visible to another" do
      tenant1 = TenantsFixtures.tenant_fixture()
      tenant2 = TenantsFixtures.tenant_fixture()

      # Create account in tenant1
      {:ok, _} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant1.id,
            source_system: "manual",
            source_id: "isolated-001",
            name: "Tenant1 Only Account",
            code: "T1001"
          },
          tenant: tenant1.id
        )

      # Query from tenant2
      {:ok, tenant2_accounts} = Ledger.list_canonical_accounts(tenant: tenant2.id)

      refute Enum.any?(tenant2_accounts, &(&1.code == "T1001"))
    end
  end
end
