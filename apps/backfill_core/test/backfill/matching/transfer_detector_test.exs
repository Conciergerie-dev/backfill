# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Matching.TransferDetectorTest do
  use Backfill.DataCase, async: true

  alias Ash
  alias Backfill.Domains.Banking
  alias Backfill.Matching.TransferDetector
  alias Backfill.Repo
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.Resources.Finance.BankTransaction
  alias Backfill.TenantsFixtures

  describe "find_transfer_match/3" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      checking =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "checking_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      savings =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "savings_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Savings",
            account_type: "savings",
            currency: "USD"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, checking: checking, savings: savings}
    end

    test "finds matching transaction with opposite amount on different account", %{
      tenant: tenant,
      checking: checking,
      savings: savings
    } do
      posted_at = DateTime.utc_now()

      # Outgoing from checking (-500)
      out_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER TO SAVINGS",
          posted_at: posted_at
        )

      # Incoming to savings (+500)
      _in_txn =
        create_bank_transaction!(tenant, savings,
          amount: Decimal.new("500.00"),
          description: "TRANSFER FROM CHECKING",
          posted_at: posted_at
        )

      {:ok, match} = TransferDetector.find_transfer_match(out_txn, tenant)
      assert match != nil
      assert match.bank_account_id == savings.id
      assert Decimal.equal?(match.amount, Decimal.new("500.00"))
    end

    test "respects date window", %{tenant: tenant, checking: checking, savings: savings} do
      now = DateTime.utc_now()
      five_days_ago = DateTime.add(now, -5, :day)

      # Outgoing from checking today
      out_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER",
          posted_at: now
        )

      # Incoming to savings 5 days ago (outside default 3-day window)
      _in_txn =
        create_bank_transaction!(tenant, savings,
          amount: Decimal.new("500.00"),
          description: "TRANSFER",
          posted_at: five_days_ago
        )

      # Default 3-day window - should not match
      {:ok, match} = TransferDetector.find_transfer_match(out_txn, tenant)
      assert match == nil

      # Extended 7-day window - should match
      {:ok, match} = TransferDetector.find_transfer_match(out_txn, tenant, date_window_days: 7)
      assert match != nil
    end

    test "ignores already linked transactions", %{
      tenant: tenant,
      checking: checking,
      savings: savings
    } do
      posted_at = DateTime.utc_now()

      out_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER",
          posted_at: posted_at
        )

      # Create then update to set transfer_pair_id (not accepted on create)
      in_txn =
        create_bank_transaction!(tenant, savings,
          amount: Decimal.new("500.00"),
          description: "TRANSFER",
          posted_at: posted_at
        )

      # Update to mark as already linked
      in_txn
      |> Ecto.Changeset.change(transfer_pair_id: Ecto.UUID.generate())
      |> Repo.update!()

      {:ok, match} = TransferDetector.find_transfer_match(out_txn, tenant)
      assert match == nil
    end

    test "ignores excluded transactions", %{tenant: tenant, checking: checking, savings: savings} do
      posted_at = DateTime.utc_now()

      out_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER",
          posted_at: posted_at
        )

      # Excluded transaction
      _in_txn =
        create_bank_transaction!(tenant, savings,
          amount: Decimal.new("500.00"),
          description: "TRANSFER",
          posted_at: posted_at,
          status: "excluded"
        )

      {:ok, match} = TransferDetector.find_transfer_match(out_txn, tenant)
      assert match == nil
    end

    test "does not match transactions on same account", %{tenant: tenant, checking: checking} do
      posted_at = DateTime.utc_now()

      out_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER OUT",
          posted_at: posted_at
        )

      # Same account - should not match
      _in_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("500.00"),
          description: "TRANSFER IN",
          posted_at: posted_at
        )

      {:ok, match} = TransferDetector.find_transfer_match(out_txn, tenant)
      assert match == nil
    end

    test "returns nil for non-transfer transactions", %{tenant: tenant, checking: checking} do
      # Regular expense - not a transfer candidate
      txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-50.00"),
          description: "STARBUCKS COFFEE",
          transaction_type: "expense"
        )

      {:ok, match} = TransferDetector.find_transfer_match(txn, tenant)
      assert match == nil
    end
  end

  describe "link_transfer_pair/3" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      checking =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "checking_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      savings =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "savings_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Savings",
            account_type: "savings",
            currency: "USD"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, checking: checking, savings: savings}
    end

    test "rejects heuristic transfer pairing without persisted authority", %{
      tenant: tenant,
      checking: checking,
      savings: savings
    } do
      posted_at = DateTime.utc_now()

      out_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER",
          posted_at: posted_at
        )

      in_txn =
        create_bank_transaction!(tenant, savings,
          amount: Decimal.new("500.00"),
          description: "TRANSFER",
          posted_at: posted_at
        )

      assert {:error, :persisted_transfer_pair_authority_required} =
               TransferDetector.link_transfer_pair(out_txn, in_txn, tenant)

      assert is_nil(Ash.get!(BankTransaction, out_txn.id, tenant: tenant.id).transfer_pair_id)
      assert is_nil(Ash.get!(BankTransaction, in_txn.id, tenant: tenant.id).transfer_pair_id)
    end

    test "argument order cannot promote heuristic selection into authority", %{
      tenant: tenant,
      checking: checking,
      savings: savings
    } do
      posted_at = DateTime.utc_now()

      # Create with positive amount first
      positive_txn =
        create_bank_transaction!(tenant, savings,
          amount: Decimal.new("500.00"),
          description: "TRANSFER",
          posted_at: posted_at
        )

      negative_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER",
          posted_at: posted_at
        )

      assert {:error, :persisted_transfer_pair_authority_required} =
               TransferDetector.link_transfer_pair(positive_txn, negative_txn, tenant)

      assert is_nil(
               Ash.get!(BankTransaction, positive_txn.id, tenant: tenant.id).transfer_pair_id
             )

      assert is_nil(
               Ash.get!(BankTransaction, negative_txn.id, tenant: tenant.id).transfer_pair_id
             )
    end
  end

  describe "detect_transfers/3" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

      checking =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "checking_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Checking",
            account_type: "checking",
            currency: "USD"
          },
          tenant: tenant.id
        )

      savings =
        Ash.create!(
          BankAccount,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "savings_#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Savings",
            account_type: "savings",
            currency: "USD"
          },
          tenant: tenant.id
        )

      %{tenant: tenant, checking: checking, savings: savings}
    end

    test "finds unlinked transfer pairs", %{tenant: tenant, checking: checking, savings: savings} do
      posted_at = DateTime.utc_now()

      _out_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER TO SAVINGS",
          transaction_type: "transfer_out",
          posted_at: posted_at
        )

      _in_txn =
        create_bank_transaction!(tenant, savings,
          amount: Decimal.new("500.00"),
          description: "TRANSFER FROM CHECKING",
          transaction_type: "transfer_in",
          posted_at: posted_at
        )

      {:ok, pairs} = TransferDetector.detect_transfers(checking.id, tenant)

      assert length(pairs) == 1
      {t1, t2} = hd(pairs)
      amounts = [t1.amount, t2.amount] |> Enum.map(&Decimal.to_string/1) |> Enum.sort()
      assert amounts == ["-500.00", "500.00"]
    end

    test "auto_link fails closed without persisted pair authority", %{
      tenant: tenant,
      checking: checking,
      savings: savings
    } do
      posted_at = DateTime.utc_now()

      out_txn =
        create_bank_transaction!(tenant, checking,
          amount: Decimal.new("-500.00"),
          description: "TRANSFER",
          transaction_type: "transfer_out",
          posted_at: posted_at
        )

      _in_txn =
        create_bank_transaction!(tenant, savings,
          amount: Decimal.new("500.00"),
          description: "TRANSFER",
          transaction_type: "transfer_in",
          posted_at: posted_at
        )

      assert {:error, :persisted_transfer_pair_authority_required} =
               TransferDetector.detect_transfers(checking.id, tenant, auto_link: true)

      reloaded = Ash.get!(BankTransaction, out_txn.id, tenant: tenant.id)
      assert is_nil(reloaded.transfer_pair_id)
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

    status = Map.fetch!(attrs, :status)
    transaction = Ash.create!(BankTransaction, Map.delete(attrs, :status), tenant: tenant.id)

    if status in [:excluded, "excluded"] do
      Banking.exclude_bank_transaction!(transaction, %{reason: "detector fixture"},
        tenant: tenant.id,
        authorize?: false
      )
    else
      transaction
    end
  end
end
