# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Matching.DataQualityCheckerTest do
  use Backfill.DataCase, async: true

  alias Ash
  alias Backfill.Domains.Banking
  alias Backfill.Matching.DataQualityChecker
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.Resources.Finance.BankTransaction
  alias Backfill.TenantsFixtures

  describe "check_transaction/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      bank_account =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "acc_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, bank_account: bank_account}
    end

    test "detects duplicate transactions", %{tenant: tenant, bank_account: bank_account} do
      posted_at = DateTime.utc_now()

      # First transaction
      txn1 =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-100.00"),
          description: "STARBUCKS COFFEE",
          posted_at: posted_at
        )

      # Duplicate - same amount, date, description
      txn2 =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-100.00"),
          description: "STARBUCKS COFFEE",
          posted_at: posted_at
        )

      issues = DataQualityChecker.check_transaction(txn1, tenant)

      assert Enum.any?(issues, fn
               {:duplicate, id} ->
                 id == txn2.id

               _ ->
                 false
             end)
    end

    test "flags large amounts (>= $10k)", %{tenant: tenant, bank_account: bank_account} do
      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-15000.00"),
          description: "Large Purchase"
        )

      issues = DataQualityChecker.check_transaction(txn, tenant)

      assert Enum.any?(issues, fn
               {:large_amount, amt} -> Decimal.equal?(amt, Decimal.new("15000.00"))
               _ -> false
             end)
    end

    test "does not flag amounts under $10k", %{tenant: tenant, bank_account: bank_account} do
      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-5000.00"),
          description: "Medium Purchase"
        )

      issues = DataQualityChecker.check_transaction(txn, tenant)

      refute Enum.any?(issues, fn
               {:large_amount, _} -> true
               _ -> false
             end)
    end

    test "does not flag stale unmatched transactions", %{
      tenant: tenant,
      bank_account: bank_account
    } do
      old_date = DateTime.add(DateTime.utc_now(), -35, :day)

      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "Old Transaction",
          posted_at: old_date,
          status: "pending"
        )

      issues = DataQualityChecker.check_transaction(txn, tenant)

      refute Enum.any?(issues, &match?({:stale_unmatched, _}, &1))
    end

    test "does not flag recent pending transactions", %{
      tenant: tenant,
      bank_account: bank_account
    } do
      # Transaction 10 days ago
      recent_date = DateTime.add(DateTime.utc_now(), -10, :day)

      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "Recent Transaction",
          posted_at: recent_date,
          status: "pending"
        )

      issues = DataQualityChecker.check_transaction(txn, tenant)

      refute Enum.any?(issues, fn
               {:stale_unmatched, _} -> true
               _ -> false
             end)
    end

    test "does not flag posted transactions as stale", %{
      tenant: tenant,
      bank_account: bank_account
    } do
      # Old transaction but already posted
      old_date = DateTime.add(DateTime.utc_now(), -45, :day)

      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "Posted Old Transaction",
          posted_at: old_date,
          status: "posted"
        )

      issues = DataQualityChecker.check_transaction(txn, tenant)

      refute Enum.any?(issues, fn
               {:stale_unmatched, _} -> true
               _ -> false
             end)
    end

    test "returns empty list for clean transaction", %{
      tenant: tenant,
      bank_account: bank_account
    } do
      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "Clean Transaction"
        )

      issues = DataQualityChecker.check_transaction(txn, tenant)

      assert issues == []
    end
  end

  describe "find_duplicates/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      bank_account =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "acc_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, bank_account: bank_account}
    end

    test "finds duplicates by amount and description", %{
      tenant: tenant,
      bank_account: bank_account
    } do
      posted_at = DateTime.utc_now()

      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-75.00"),
          description: "GROCERY STORE",
          posted_at: posted_at
        )

      dup =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-75.00"),
          description: "GROCERY STORE",
          posted_at: posted_at
        )

      {:ok, duplicates} = DataQualityChecker.find_duplicates(txn, tenant)

      assert length(duplicates) == 1
      assert hd(duplicates).id == dup.id
    end

    test "matches transactions with similar descriptions", %{
      tenant: tenant,
      bank_account: bank_account
    } do
      posted_at = DateTime.utc_now()

      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "AMAZON MARKETPLACE",
          posted_at: posted_at
        )

      # Similar but not exact description
      dup =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "AMAZON MARKETPLACE ORDER#123",
          posted_at: posted_at
        )

      {:ok, duplicates} = DataQualityChecker.find_duplicates(txn, tenant)

      assert length(duplicates) == 1
      assert hd(duplicates).id == dup.id
    end

    test "does not match different amounts", %{tenant: tenant, bank_account: bank_account} do
      posted_at = DateTime.utc_now()

      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "COFFEE SHOP",
          posted_at: posted_at
        )

      # Different amount
      _other =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-75.00"),
          description: "COFFEE SHOP",
          posted_at: posted_at
        )

      {:ok, duplicates} = DataQualityChecker.find_duplicates(txn, tenant)

      assert duplicates == []
    end

    test "does not match transactions outside date window", %{
      tenant: tenant,
      bank_account: bank_account
    } do
      now = DateTime.utc_now()
      three_days_ago = DateTime.add(now, -3, :day)

      txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "SUBSCRIPTION",
          posted_at: now
        )

      # Outside the 1-day window
      _old =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "SUBSCRIPTION",
          posted_at: three_days_ago
        )

      {:ok, duplicates} = DataQualityChecker.find_duplicates(txn, tenant)

      assert duplicates == []
    end
  end

  describe "check_account/3" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      bank_account =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "acc_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, bank_account: bank_account}
    end

    test "returns map of issues for account", %{tenant: tenant, bank_account: bank_account} do
      posted_at = DateTime.utc_now()

      # Create a large transaction
      large_txn =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-25000.00"),
          description: "Large Wire Transfer",
          posted_at: posted_at
        )

      # Create a clean transaction
      _clean =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-100.00"),
          description: "Normal Transaction",
          posted_at: posted_at
        )

      {:ok, issues_map} = DataQualityChecker.check_account(bank_account.id, tenant)

      assert map_size(issues_map) >= 1
      assert Map.has_key?(issues_map, large_txn.id)

      large_issues = Map.get(issues_map, large_txn.id)
      assert Enum.any?(large_issues, &match?({:large_amount, _}, &1))
    end
  end

  describe "account_summary/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      bank_account =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "acc_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, bank_account: bank_account}
    end

    test "returns summary stats", %{tenant: tenant, bank_account: bank_account} do
      posted_at = DateTime.utc_now()
      old_date = DateTime.add(DateTime.utc_now(), -45, :day)

      # Large amount
      _large =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-20000.00"),
          description: "Large",
          posted_at: posted_at
        )

      # Old pending transactions are not quality issues by themselves.
      _stale =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-50.00"),
          description: "Old Pending",
          posted_at: old_date,
          status: "pending"
        )

      # Clean
      _clean =
        create_bank_transaction!(tenant, bank_account,
          amount: Decimal.new("-25.00"),
          description: "Normal",
          posted_at: posted_at
        )

      {:ok, summary} = DataQualityChecker.account_summary(bank_account.id, tenant)

      assert summary.total_issues >= 1
      assert summary.large_amounts >= 1
      assert summary.stale_unmatched == 0
    end
  end

  # Helpers

  defp create_bank_transaction!(tenant, bank_account, opts) do
    attrs = %{
      tenant_id: tenant.id,
      bank_account_id: bank_account.id,
      source_system: Keyword.get(opts, :source_system, "test"),
      source_id: Keyword.get(opts, :source_id, "txn_#{System.unique_integer([:positive])}"),
      amount: Keyword.get(opts, :amount, Decimal.new("50.00")),
      currency: bank_account.currency,
      posted_at: Keyword.get(opts, :posted_at, DateTime.utc_now()),
      description: Keyword.get(opts, :description, "Test Transaction"),
      transaction_type: Keyword.get(opts, :transaction_type, "other"),
      status: Keyword.get(opts, :status, "pending")
    }

    if attrs.status in [:pending, "pending"] do
      Ash.create!(BankTransaction, attrs, tenant: tenant.id)
    else
      canonical =
        attrs
        |> Map.drop([:tenant_id, :bank_account_id])
        |> Map.new(fn {key, value} -> {to_string(key), value} end)

      {:ok, transaction} =
        Banking.ingest_bank_transaction(
          %{
            "tenant_id" => tenant.id,
            "bank_account_id" => bank_account.id,
            "canonical" => canonical
          },
          tenant: tenant.id,
          authorize?: false
        )

      transaction
    end
  end
end
