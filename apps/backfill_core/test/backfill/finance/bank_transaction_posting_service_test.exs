# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.BankTransactionPostingServiceTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Banking
  alias Backfill.Finance.BankTransactionPostingService, as: Service
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Resources.Finance.Account

  describe "validate_required_account/1" do
    test "requires an expense account for expense-type transactions" do
      assert {:error, message} = Service.validate_required_account(%{transaction_type: "expense"})
      assert message =~ "Expense account is required"

      assert :ok =
               Service.validate_required_account(%{
                 transaction_type: "expense",
                 expense_account_id: "acc-1"
               })
    end

    test "requires an income account for deposits" do
      assert {:error, message} = Service.validate_required_account(%{transaction_type: "deposit"})
      assert message =~ "Income account is required"
    end

    test "requires a transfer account for transfer types" do
      for type <- ["transfer_in", "transfer_out", "credit_card_payment"] do
        assert {:error, message} = Service.validate_required_account(%{transaction_type: type})

        assert message =~ "Transfer account is required"
      end
    end

    test "accepts string-keyed form params and treats empty strings as missing" do
      form = %{"transaction_type" => "expense", "expense_account_id" => ""}
      assert {:error, _message} = Service.validate_required_account(form)

      form = %{"transaction_type" => "expense", "expense_account_id" => "acc-1"}
      assert :ok = Service.validate_required_account(form)
    end

    test "passes matching-flow and unknown types through" do
      assert :ok = Service.validate_required_account(%{transaction_type: "invoice_payment"})
      assert :ok = Service.validate_required_account(%{transaction_type: "bill_payment"})
      assert :ok = Service.validate_required_account(%{transaction_type: nil})
    end
  end

  describe "suggested_categorize_params/1" do
    test "builds params from a complete expense suggestion" do
      txn = %{
        transaction_type: "expense",
        expense_account_id: "acc-1",
        category: "Software",
        vendor_id: "vendor-1",
        customer_id: nil
      }

      assert {:ok, params} = Service.suggested_categorize_params(txn)

      assert params == %{
               transaction_type: "expense",
               expense_account_id: "acc-1",
               category: "Software",
               vendor_id: "vendor-1"
             }
    end

    test "builds params for deposits and transfers" do
      deposit = %{transaction_type: "deposit", revenue_account_id: "acc-2", customer_id: "c-1"}
      assert {:ok, params} = Service.suggested_categorize_params(deposit)
      assert params[:revenue_account_id] == "acc-2"
      assert params[:customer_id] == "c-1"

      transfer = %{transaction_type: "transfer_out", transfer_account_id: "acc-3"}
      assert {:ok, params} = Service.suggested_categorize_params(transfer)
      assert params[:transfer_account_id] == "acc-3"
    end

    test "returns :incomplete when the required account is missing" do
      assert :incomplete = Service.suggested_categorize_params(%{transaction_type: "expense"})
      assert :incomplete = Service.suggested_categorize_params(%{transaction_type: "deposit"})
      refute Service.suggestion_complete?(%{transaction_type: "expense"})
    end

    test "returns :incomplete for matching-flow and unknown types" do
      txn = %{transaction_type: "invoice_payment", revenue_account_id: "acc-2"}
      assert :incomplete = Service.suggested_categorize_params(txn)
      assert :incomplete = Service.suggested_categorize_params(%{transaction_type: "other"})
      assert :incomplete = Service.suggested_categorize_params(%{transaction_type: nil})
    end
  end

  describe "suggested_account_id/1" do
    test "returns the account the transaction type points at" do
      assert Service.suggested_account_id(%{
               transaction_type: "expense",
               expense_account_id: "acc-1"
             }) == "acc-1"

      assert Service.suggested_account_id(%{
               transaction_type: "deposit",
               revenue_account_id: "acc-2"
             }) == "acc-2"

      assert Service.suggested_account_id(%{
               transaction_type: "credit_card_payment",
               transfer_account_id: "acc-3"
             }) == "acc-3"

      assert Service.suggested_account_id(%{transaction_type: "other"}) == nil
    end
  end

  describe "categorize_and_post/4" do
    test "generic callers cannot synthesize a stale posted-version link" do
      tenant = tenant_fixture()
      bank_account = create_bank_account!(tenant)
      transaction = create_bank_transaction!(tenant, bank_account)
      version_id = Ecto.UUID.generate()

      assert {:error, _reason} =
               Banking.update_bank_transaction(
                 transaction,
                 %{canonical_document_version_id: version_id, status: :posted},
                 tenant: tenant.id
               )

      {:ok, reloaded} = Banking.get_bank_transaction(transaction.id, tenant: tenant.id)
      assert is_nil(reloaded.canonical_document_version_id)
      assert reloaded.status == :pending
    end

    test "does not bypass categorize_params when an expense transaction carries a stale matched_vendor_bill_id" do
      tenant = tenant_fixture(%{with_default_chart: true, functional_currency: "EUR"})
      _conn = ConnectionDefaults.ensure_api_connection_id!(tenant)
      {user, _tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
      actor = Actor.new(user, tenant, tenant_user)

      bank_gl =
        Account
        |> Ash.Query.for_read(:by_slot, %{slot: "cash"})
        |> Ash.read_one!(tenant: tenant.id)

      expense_account =
        Account
        |> Ash.Query.for_read(:by_slot, %{slot: "expense"})
        |> Ash.read_one!(tenant: tenant.id)

      {:ok, bank_account} =
        Banking.create_bank_account(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "acc_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Test Checking",
            account_type: "checking",
            currency: "EUR",
            gl_account_id: bank_gl.id,
            status: :active
          },
          tenant: tenant.id
        )

      {:ok, txn} =
        Banking.create_bank_transaction(
          %{
            tenant_id: tenant.id,
            bank_account_id: bank_account.id,
            source_system: "qonto",
            source_id: "txn_#{System.unique_integer([:positive])}",
            amount: Decimal.new("-42.00"),
            currency: "EUR",
            posted_at: DateTime.utc_now(),
            description: "OVH SAS",
            merchant_name: "OVH",
            transaction_type: "bill_payment",
            metadata: %{"matched_vendor_bill_id" => Ecto.UUID.generate()},
            status: :pending
          },
          tenant: tenant.id
        )

      {:ok, txn} =
        Banking.categorize_bank_transaction(
          txn,
          %{transaction_type: "expense", expense_account_id: expense_account.id},
          tenant: tenant.id,
          actor: actor
        )

      assert {:error, {:post, _txn, reason}} =
               Service.categorize_and_post(
                 txn,
                 %{transaction_type: "bill_payment"},
                 tenant,
                 actor: actor
               )

      assert reason == :bank_transaction_posting_target_required

      {:ok, reloaded} = Banking.get_bank_transaction(txn.id, tenant: tenant.id)
      assert reloaded.status == :pending
      assert reloaded.transaction_type == "expense"
    end
  end

  defp create_bank_account!(tenant) do
    {:ok, account} =
      Banking.create_bank_account(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "acc_#{System.unique_integer([:positive])}",
          institution_name: "Test Bank",
          name: "Test Checking",
          account_type: "checking",
          currency: "USD",
          status: :active
        },
        tenant: tenant.id
      )

    account
  end

  defp create_bank_transaction!(tenant, bank_account) do
    {:ok, transaction} =
      Banking.create_bank_transaction(
        %{
          tenant_id: tenant.id,
          bank_account_id: bank_account.id,
          source_system: "test",
          source_id: "txn_#{System.unique_integer([:positive])}",
          amount: Decimal.new("-42.00"),
          currency: "USD",
          posted_at: DateTime.utc_now(),
          description: "ANTHROPIC CLAUDE",
          merchant_name: "ANTHROPIC",
          transaction_type: "other",
          status: :pending
        },
        tenant: tenant.id
      )

    transaction
  end
end
