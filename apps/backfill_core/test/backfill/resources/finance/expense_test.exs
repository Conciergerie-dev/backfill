# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.ExpenseTest do
  use Backfill.DataCase, async: true

  @moduletag sandbox_isolation: "REPEATABLE READ"
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Domains.Finance
  alias Backfill.Domains.Ledger
  alias Backfill.Policies.Engine
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.Expense
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures
  alias Backfill.Workers.RunPoliciesWorker
  require Ash.Query

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    Backfill.Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  describe "create_expense/2" do
    test "creates expense with required attributes", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        expense_date: Date.utc_today(),
        amount: Decimal.new("99.99"),
        currency: "USD",
        description: "Office supplies"
      }

      {:ok, expense} = create_expense(attrs, tenant: tenant.id)

      assert expense.expense_date == Date.utc_today()
      assert Decimal.equal?(expense.amount, Decimal.new("99.99"))
      assert expense.currency == "USD"
      assert expense.description == "Office supplies"
      assert expense.approval_status == :draft
    end

    test "stores normalized accounting dates and falls back to expense_date", %{tenant: tenant} do
      {:ok, explicit} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: ~D[2026-04-01],
            document_date: ~D[2026-04-02],
            effective_date: ~D[2026-04-03],
            amount: Decimal.new("99.99")
          },
          tenant: tenant.id
        )

      {:ok, fallback} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: ~D[2026-04-04],
            amount: Decimal.new("50.00")
          },
          tenant: tenant.id
        )

      assert explicit.document_date == ~D[2026-04-02]
      assert explicit.effective_date == ~D[2026-04-03]
      assert fallback.document_date == ~D[2026-04-04]
      assert fallback.effective_date == ~D[2026-04-04]
    end

    test "auto-generates source_id and source_system if not provided", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        expense_date: Date.utc_today(),
        amount: Decimal.new("50.00")
      }

      {:ok, expense} = create_expense(attrs, tenant: tenant.id)

      assert not is_nil(expense.source_id)
      assert expense.source_system == "manual"
    end

    test "requires expense_date", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        amount: Decimal.new("50.00")
      }

      assert {:error, _} = create_expense(attrs, tenant: tenant.id)
    end

    test "requires amount", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        expense_date: Date.utc_today()
      }

      assert {:error, _} = create_expense(attrs, tenant: tenant.id)
    end

    test "creates expense with full details", %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      expense_account = Enum.find(accounts, &(&1.slot == "expense"))

      attrs = %{
        tenant_id: tenant.id,
        expense_date: Date.utc_today(),
        amount: Decimal.new("250.00"),
        currency: "USD",
        tax_amount: Decimal.new("20.00"),
        description: "Business lunch",
        category: "Meals",
        vendor_name: "Local Restaurant",
        expense_account_id: expense_account.id,
        payment_method: "credit_card",
        payment_method_type: "credit_card",
        payment_method_details: %{"brand" => "visa", "last4" => "4242"},
        is_1099_eligible: true,
        form_1099_type: "1099-MISC"
      }

      {:ok, expense} = create_expense(attrs, tenant: tenant.id)

      assert Decimal.equal?(expense.tax_amount, Decimal.new("20.00"))
      assert expense.category == "Meals"
      assert expense.vendor_name == "Local Restaurant"
      assert expense.expense_account_id == expense_account.id
      assert expense.payment_method_type == "credit_card"
      assert expense.payment_method_details["last4"] == "4242"
      assert expense.is_1099_eligible
      assert expense.form_1099_type == "1099-MISC"
    end
  end

  describe "update_expense/3" do
    test "updates expense attributes", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("100.00"),
            description: "Original"
          },
          tenant: tenant.id
        )

      {:ok, updated} =
        Finance.update_expense(
          expense,
          %{description: "Updated description", category: "Travel"},
          tenant: tenant.id
        )

      assert updated.description == "Updated description"
      assert updated.category == "Travel"
    end
  end

  describe "attach_expense_receipt/3 ownership" do
    setup %{tenant: tenant} do
      expense =
        create_expense!(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("75.00")},
          tenant: tenant.id
        )

      {:ok, expense: expense}
    end

    test "accepts legacy and record attachment keys owned by the expense", %{
      tenant: tenant,
      expense: expense
    } do
      for key <- [
            "attachments/#{tenant.id}/#{expense.id}/receipt.pdf",
            "attachments/#{tenant.id}/expense/#{expense.id}/#{Ecto.UUID.generate()}/receipt.pdf"
          ] do
        assert {:ok, updated} =
                 Finance.attach_expense_receipt(expense, %{receipt_storage_path: key},
                   tenant: tenant.id
                 )

        assert updated.receipt_storage_path == key
      end
    end

    test "rejects another tenant, another expense, wrong record types and traversal", %{
      tenant: tenant,
      expense: expense
    } do
      other_tenant = TenantsFixtures.tenant_fixture()
      other_expense_id = Ecto.UUID.generate()

      for key <- [
            "attachments/#{other_tenant.id}/#{expense.id}/receipt.pdf",
            "attachments/#{other_tenant.id}/expense/#{expense.id}/#{Ecto.UUID.generate()}/receipt.pdf",
            "attachments/#{tenant.id}/#{other_expense_id}/receipt.pdf",
            "attachments/#{tenant.id}/expense/#{other_expense_id}/#{Ecto.UUID.generate()}/receipt.pdf",
            "attachments/#{tenant.id}/invoice/#{expense.id}/#{Ecto.UUID.generate()}/receipt.pdf",
            "attachments/#{tenant.id}/../#{other_tenant.id}/#{expense.id}/receipt.pdf"
          ] do
        assert {:error, error} =
                 Finance.attach_expense_receipt(expense, %{receipt_storage_path: key},
                   tenant: tenant.id
                 )

        assert Exception.message(error) =~ "must belong to this expense and tenant"
      end

      assert Finance.get_expense!(expense.id, tenant: tenant.id).receipt_storage_path == nil
    end

    test "the general update action cannot bypass receipt ownership", %{
      tenant: tenant,
      expense: expense
    } do
      key = "attachments/#{Ecto.UUID.generate()}/#{expense.id}/receipt.pdf"

      assert {:error, error} =
               Finance.update_expense(expense, %{receipt_storage_path: key}, tenant: tenant.id)

      assert Exception.message(error) =~ "must belong to this expense and tenant"
    end

    test "creation cannot seed a foreign receipt key", %{tenant: tenant} do
      assert {:error, error} =
               create_expense(
                 %{
                   tenant_id: tenant.id,
                   expense_date: Date.utc_today(),
                   amount: Decimal.new("75.00"),
                   receipt_storage_path:
                     "attachments/#{Ecto.UUID.generate()}/#{Ecto.UUID.generate()}/receipt.pdf"
                 },
                 tenant: tenant.id
               )

      assert Exception.message(error) =~ "must belong to this expense and tenant"
    end
  end

  describe "expense workflow" do
    test "submit_expense/2 changes status to pending", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("75.00")},
          tenant: tenant.id
        )

      assert expense.approval_status == :draft

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      assert submitted.approval_status == :pending_approval
      assert not is_nil(submitted.submitted_at)
    end

    test "submit_expense/2 fails for non-draft expenses", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("75.00")},
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      # Try to submit again
      assert {:error, _} = Finance.submit_expense(submitted, tenant: tenant.id)
    end

    test "approve_expense/2 changes status to approved", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("100.00")},
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      {:ok, approved} =
        Finance.approve_expense(submitted, %{approved_by: "manager@example.com"},
          tenant: tenant.id
        )

      assert approved.approval_status == :approved
      assert approved.approved_by == "manager@example.com"
      assert not is_nil(approved.approved_at)
    end

    test "approve_expense/2 fails for non-pending expenses", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("100.00")},
          tenant: tenant.id
        )

      # Try to approve draft expense
      assert {:error, _} =
               Finance.approve_expense(expense, %{approved_by: "manager"}, tenant: tenant.id)
    end

    test "reject_expense/2 changes status to rejected", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("100.00")},
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)
      {:ok, rejected} = Finance.reject_expense(submitted, tenant: tenant.id)

      assert rejected.approval_status == :rejected
    end

    test "direct void_expense/2 fails closed without writer authority", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("50.00")},
          tenant: tenant.id
        )

      assert {:error, error} = Finance.void_expense(expense, tenant: tenant.id)
      assert Exception.message(error) =~ "authenticated_gl_tombstone_context_required"

      persisted = Ash.get!(Expense, expense.id, tenant: tenant.id, authorize?: false)
      assert persisted.approval_status == :draft
    end

    test "direct void_expense/2 cannot mutate an approved expense", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("50.00")},
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      {:ok, approved} =
        Finance.approve_expense(submitted, %{approved_by: "manager"}, tenant: tenant.id)

      assert {:error, error} = Finance.void_expense(approved, tenant: tenant.id)
      assert Exception.message(error) =~ "authenticated_gl_tombstone_context_required"

      persisted = Ash.get!(Expense, approved.id, tenant: tenant.id, authorize?: false)
      assert persisted.approval_status == :approved
    end
  end

  describe "categorize_expense/2" do
    test "sets category and account", %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      expense_account = Enum.find(accounts, &(&1.slot == "expense"))

      {:ok, expense} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("200.00")},
          tenant: tenant.id
        )

      {:ok, categorized} =
        Finance.categorize_expense(
          expense,
          %{
            category: "Office Supplies",
            expense_account_id: expense_account.id,
            vendor_name: "Staples"
          },
          tenant: tenant.id
        )

      assert categorized.category == "Office Supplies"
      assert categorized.expense_account_id == expense_account.id
      assert categorized.vendor_name == "Staples"
    end
  end

  describe "list_expenses_by_status/2" do
    test "filters expenses by status", %{tenant: tenant} do
      {:ok, draft} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("100.00")},
          tenant: tenant.id
        )

      {:ok, pending} =
        create_expense(
          %{tenant_id: tenant.id, expense_date: Date.utc_today(), amount: Decimal.new("200.00")},
          tenant: tenant.id
        )

      {:ok, _} = Finance.submit_expense(pending, tenant: tenant.id)

      {:ok, drafts} = Finance.list_expenses_by_status(:draft, tenant: tenant.id)
      {:ok, pendings} = Finance.list_expenses_by_status(:pending_approval, tenant: tenant.id)

      assert Enum.any?(drafts, &(&1.id == draft.id))
      refute Enum.any?(drafts, &(&1.id == pending.id))
      assert Enum.any?(pendings, &(&1.id == pending.id))
    end
  end

  describe "list_expenses_by_category/2" do
    test "filters expenses by category", %{tenant: tenant} do
      {:ok, _travel} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("500.00"),
            category: "Travel"
          },
          tenant: tenant.id
        )

      {:ok, _meals} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("50.00"),
            category: "Meals"
          },
          tenant: tenant.id
        )

      {:ok, travel_expenses} = Finance.list_expenses_by_category("Travel", tenant: tenant.id)

      assert length(travel_expenses) >= 1
      assert Enum.all?(travel_expenses, &(&1.category == "Travel"))
    end
  end

  describe "list_expenses_in_date_range/3" do
    test "filters expenses by date range", %{tenant: tenant} do
      {:ok, _old} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: ~D[2025-01-01],
            amount: Decimal.new("100.00")
          },
          tenant: tenant.id
        )

      {:ok, current} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: ~D[2025-01-15],
            amount: Decimal.new("200.00")
          },
          tenant: tenant.id
        )

      {:ok, expenses} =
        Finance.list_expenses_in_date_range(
          ~D[2025-01-10],
          ~D[2025-01-20],
          tenant: tenant.id
        )

      assert Enum.any?(expenses, &(&1.id == current.id))
    end
  end

  describe "expense module functions" do
    test "statuses/0 returns valid status values" do
      statuses = Expense.statuses()

      assert :draft in statuses
      assert :pending_approval in statuses
      assert :approved in statuses
      assert :rejected in statuses
      assert :void in statuses
    end

    test "source_systems/0 returns valid source systems" do
      systems = Expense.source_systems()

      assert "manual" in systems
      assert "bank_import" in systems
      assert "ocr" in systems
    end
  end

  describe "tenant isolation" do
    test "expenses from one tenant are not visible to another" do
      tenant1 = TenantsFixtures.tenant_fixture()
      tenant2 = TenantsFixtures.tenant_fixture()

      {:ok, _} =
        create_expense(
          %{
            tenant_id: tenant1.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("999.99"),
            description: "Tenant1 Only"
          },
          tenant: tenant1.id
        )

      {:ok, tenant2_expenses} = Finance.list_expenses(tenant: tenant2.id)

      refute Enum.any?(tenant2_expenses, &(&1.description == "Tenant1 Only"))
    end
  end

  describe "manual expense approval creates version and JEs" do
    test "approving a manual expense creates a canonical version", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: ~D[2025-03-19],
            amount: Decimal.new("800.00"),
            description: "Franchise tax",
            vendor_name: "California Franchise Tax Board"
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      {:ok, approved} =
        Finance.approve_expense(submitted, %{approved_by: "admin@example.com"}, tenant: tenant.id)

      assert approved.approval_status == :approved

      # Verify canonical version was created
      versions =
        CanonicalVersion
        |> Ash.Query.filter(document_id == ^approved.id)
        |> Ash.read!(tenant: tenant.id, authorize?: false)

      assert length(versions) == 1
      version = hd(versions)
      assert version.document_type == "finance.expense"
      assert version.latest == true

      # Verify payload contains expense data
      payload = version.payload
      assert payload["amount"] == "800.00" or payload["amount"] == "800"
      assert payload["vendor_name"] == "California Franchise Tax Board"
    end

    test "approving a manual expense enqueues policy worker", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("150.00"),
            description: "Office supplies"
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      {:ok, _approved} =
        Finance.approve_expense(submitted, %{approved_by: "admin@example.com"}, tenant: tenant.id)

      assert_enqueued(worker: RunPoliciesWorker)
    end

    test "policy engine generates JE for approved manual expense", %{tenant: tenant} do
      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: ~D[2025-03-19],
            amount: Decimal.new("800.00"),
            description: "Franchise tax",
            vendor_name: "California Franchise Tax Board"
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      {:ok, approved} =
        Finance.approve_expense(submitted, %{approved_by: "admin@example.com"}, tenant: tenant.id)

      # Get the version that was created
      version =
        CanonicalVersion
        |> Ash.Query.filter(document_id == ^approved.id)
        |> Ash.read_one!(tenant: tenant.id, authorize?: false)

      # Run the policy engine directly
      {:ok, [policy_result]} = Engine.run_for_canonical(version)
      assert {:ok, run} = policy_result
      assert run.status == :completed
      assert run.journal_entry_id

      # Verify JE was created with correct amounts
      je = Ledger.read_one_journal_entry!(run.journal_entry_id, tenant: tenant.id)
      assert je.status == :posted
      assert je.entry_date == ~D[2025-03-19]

      je = Ash.load!(je, :lines, tenant: tenant.id)
      assert length(je.lines) == 2

      debit_line = Enum.find(je.lines, & &1.debit_amount)
      assert debit_line
      assert Decimal.equal?(debit_line.debit_amount, Decimal.new("800.00"))

      credit_line = Enum.find(je.lines, & &1.credit_amount)
      assert credit_line
      assert Decimal.equal?(credit_line.credit_amount, Decimal.new("800.00"))
    end

    test "manual expense with payment_account_id uses it for JE credit line", %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      cash_account = Enum.find(accounts, &(&1.slot == "cash"))

      {:ok, expense} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("500.00"),
            description: "Rent payment",
            payment_account_id: cash_account.id
          },
          tenant: tenant.id
        )

      {:ok, submitted} = Finance.submit_expense(expense, tenant: tenant.id)

      {:ok, approved} =
        Finance.approve_expense(submitted, %{approved_by: "admin@example.com"}, tenant: tenant.id)

      version =
        CanonicalVersion
        |> Ash.Query.filter(document_id == ^approved.id)
        |> Ash.read_one!(tenant: tenant.id, authorize?: false)

      # Verify the payment_account_id is in the payload
      assert version.payload["payment_account_id"] == cash_account.id

      # Run engine and verify credit line uses the correct account
      {:ok, [policy_result]} = Engine.run_for_canonical(version)
      {:ok, run} = policy_result

      je = Ledger.read_one_journal_entry!(run.journal_entry_id, tenant: tenant.id)
      je = Ash.load!(je, :lines, tenant: tenant.id)

      credit_line = Enum.find(je.lines, & &1.credit_amount)
      assert credit_line.account_id == cash_account.id
    end
  end

  describe "list_expenses_for_bank_transactions/2" do
    alias Backfill.Resources.Finance.BankAccount
    alias Backfill.Resources.Finance.BankTransaction

    test "returns expenses linked to the given bank transaction IDs", %{tenant: tenant} do
      # Create a bank account first
      bank_account =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "acc_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Test Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      # Create bank transactions
      txn1 =
        Ash.create!(
          BankTransaction,
          %{
            tenant_id: tenant.id,
            bank_account_id: bank_account.id,
            source_system: "test",
            source_id: "txn_#{System.unique_integer([:positive])}",
            amount: Decimal.new("-100.00"),
            currency: "USD",
            posted_at: DateTime.utc_now(),
            description: "Transaction 1"
          },
          tenant: tenant.id
        )

      txn2 =
        Ash.create!(
          BankTransaction,
          %{
            tenant_id: tenant.id,
            bank_account_id: bank_account.id,
            source_system: "test",
            source_id: "txn_#{System.unique_integer([:positive])}",
            amount: Decimal.new("-200.00"),
            currency: "USD",
            posted_at: DateTime.utc_now(),
            description: "Transaction 2"
          },
          tenant: tenant.id
        )

      unlinked_txn_id = Ash.UUID.generate()

      # Create expenses linked to bank transactions
      {:ok, expense1} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("100.00"),
            description: "Expense 1",
            bank_transaction_id: txn1.id
          },
          tenant: tenant.id
        )

      {:ok, expense2} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("200.00"),
            description: "Expense 2",
            bank_transaction_id: txn2.id
          },
          tenant: tenant.id
        )

      # Expense without bank_transaction_id
      {:ok, _expense3} =
        create_expense(
          %{
            tenant_id: tenant.id,
            expense_date: Date.utc_today(),
            amount: Decimal.new("300.00"),
            description: "Expense 3 - no bank txn"
          },
          tenant: tenant.id
        )

      # Query for specific transaction IDs
      {:ok, results} =
        Finance.list_expenses_for_bank_transactions([txn1.id, txn2.id], tenant: tenant.id)

      assert length(results) == 2
      result_ids = Enum.map(results, & &1.id)
      assert expense1.id in result_ids
      assert expense2.id in result_ids

      # Query for non-existent transaction ID
      {:ok, empty_results} =
        Finance.list_expenses_for_bank_transactions([unlinked_txn_id], tenant: tenant.id)

      assert empty_results == []
    end

    test "returns empty list when given empty list of IDs", %{tenant: tenant} do
      {:ok, results} = Finance.list_expenses_for_bank_transactions([], tenant: tenant.id)
      assert results == []
    end
  end
end
