# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BankAccountsLive.DataTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.BankAccountsLive.Data

  # ---------------------------------------------------------------------------
  # Test helpers — lightweight transaction maps that satisfy the Data functions
  # ---------------------------------------------------------------------------

  defp build_txn(overrides \\ %{}) do
    Map.merge(
      %{
        id: "txn-#{System.unique_integer([:positive])}",
        status: :pending,
        posted_at: DateTime.utc_now(),
        amount: Decimal.new("-50.00"),
        merchant_name: "Test Merchant",
        description: "Test purchase",
        category: nil,
        transaction_type: "expense",
        customer_id: nil,
        vendor_id: nil,
        expense_account_id: nil,
        expense_account_code: nil,
        revenue_account_id: nil,
        revenue_account_code: nil,
        transfer_account_id: nil,
        transfer_account_code: nil,
        reference_number: nil,
        metadata: %{}
      },
      overrides
    )
  end

  defp dt(year, month, day) do
    {:ok, dt} = DateTime.new(Date.new!(year, month, day), ~T[12:00:00], "Etc/UTC")
    dt
  end

  # ===========================================================================
  # filter_by_date/3
  # ===========================================================================

  describe "filter_by_date/3" do
    test "returns all transactions when both bounds are nil" do
      txns = [build_txn(), build_txn()]
      assert Data.filter_by_date(txns, nil, nil) == txns
    end

    test "filters by from date only" do
      old = build_txn(%{posted_at: dt(2025, 1, 1)})
      recent = build_txn(%{posted_at: dt(2025, 6, 15)})

      result = Data.filter_by_date([old, recent], ~D[2025-06-01], nil)

      assert length(result) == 1
      assert hd(result).id == recent.id
    end

    test "filters by to date only" do
      old = build_txn(%{posted_at: dt(2025, 1, 1)})
      recent = build_txn(%{posted_at: dt(2025, 6, 15)})

      result = Data.filter_by_date([old, recent], nil, ~D[2025-03-01])

      assert length(result) == 1
      assert hd(result).id == old.id
    end

    test "filters by both from and to date" do
      jan = build_txn(%{posted_at: dt(2025, 1, 15)})
      mar = build_txn(%{posted_at: dt(2025, 3, 15)})
      jun = build_txn(%{posted_at: dt(2025, 6, 15)})

      result = Data.filter_by_date([jan, mar, jun], ~D[2025-02-01], ~D[2025-04-30])

      assert length(result) == 1
      assert hd(result).id == mar.id
    end

    test "includes transactions on boundary dates" do
      boundary = build_txn(%{posted_at: dt(2025, 3, 1)})

      result = Data.filter_by_date([boundary], ~D[2025-03-01], ~D[2025-03-01])

      assert length(result) == 1
    end
  end

  # ===========================================================================
  # filter_by_status/2
  # ===========================================================================

  describe "filter_by_status/2" do
    test "returns all transactions for 'all' status" do
      txns = [
        build_txn(%{status: :pending}),
        build_txn(%{status: :posted}),
        build_txn(%{status: :excluded})
      ]

      assert Data.filter_by_status(txns, "all") == txns
    end

    test "filters to specific status" do
      pending = build_txn(%{status: :pending})
      posted = build_txn(%{status: :posted})

      result = Data.filter_by_status([pending, posted], "posted")

      assert length(result) == 1
      assert hd(result).id == posted.id
    end

    test "returns empty list when no transactions match" do
      txns = [build_txn(%{status: :pending})]

      assert Data.filter_by_status(txns, "excluded") == []
    end
  end

  # ===========================================================================
  # filter_by_transaction_type/2
  # ===========================================================================

  describe "filter_by_transaction_type/2" do
    test "returns all transactions when type is nil" do
      txns = [build_txn()]
      assert Data.filter_by_transaction_type(txns, nil) == txns
    end

    test "returns all transactions when type is empty string" do
      txns = [build_txn()]
      assert Data.filter_by_transaction_type(txns, "") == txns
    end

    test "filters to specific transaction type" do
      expense = build_txn(%{transaction_type: "expense"})
      deposit = build_txn(%{transaction_type: "deposit"})

      result = Data.filter_by_transaction_type([expense, deposit], "deposit")

      assert length(result) == 1
      assert hd(result).id == deposit.id
    end
  end

  # ===========================================================================
  # filter_by_search/2
  # ===========================================================================

  describe "filter_by_search/2" do
    test "returns all transactions for empty search" do
      txns = [build_txn()]
      assert Data.filter_by_search(txns, "") == txns
    end

    test "returns all transactions for nil search" do
      txns = [build_txn()]
      assert Data.filter_by_search(txns, nil) == txns
    end

    test "searches across merchant_name" do
      coffee = build_txn(%{merchant_name: "Starbucks Coffee", description: nil})
      grocery = build_txn(%{merchant_name: "Whole Foods", description: nil})

      result = Data.filter_by_search([coffee, grocery], "starbucks")

      assert length(result) == 1
      assert hd(result).id == coffee.id
    end

    test "searches across description" do
      txn1 = build_txn(%{description: "Monthly subscription", merchant_name: nil})
      txn2 = build_txn(%{description: "Office supplies", merchant_name: nil})

      result = Data.filter_by_search([txn1, txn2], "subscription")

      assert length(result) == 1
      assert hd(result).id == txn1.id
    end

    test "search is case-insensitive" do
      txn = build_txn(%{merchant_name: "COSTCO WHOLESALE"})

      result = Data.filter_by_search([txn], "costco")

      assert length(result) == 1
    end

    test "searches across account codes" do
      txn = build_txn(%{expense_account_code: "6100", merchant_name: nil, description: nil})

      result = Data.filter_by_search([txn], "6100")

      assert length(result) == 1
    end
  end

  # ===========================================================================
  # filter_by_customer/2
  # ===========================================================================

  describe "filter_by_customer/2" do
    test "returns all transactions when customer_id is nil" do
      txns = [build_txn()]
      assert Data.filter_by_customer(txns, nil) == txns
    end

    test "returns all transactions when customer_id is empty string" do
      txns = [build_txn()]
      assert Data.filter_by_customer(txns, "") == txns
    end

    test "filters to specific customer_id" do
      cust_id = "cust-123"
      matching = build_txn(%{customer_id: cust_id})
      other = build_txn(%{customer_id: "cust-456"})

      result = Data.filter_by_customer([matching, other], cust_id)

      assert length(result) == 1
      assert hd(result).id == matching.id
    end
  end

  # ===========================================================================
  # filter_by_vendor/2
  # ===========================================================================

  describe "filter_by_vendor/2" do
    test "returns all transactions when vendor_id is nil" do
      txns = [build_txn()]
      assert Data.filter_by_vendor(txns, nil) == txns
    end

    test "returns all transactions when vendor_id is empty string" do
      txns = [build_txn()]
      assert Data.filter_by_vendor(txns, "") == txns
    end

    test "filters to specific vendor_id" do
      vendor_id = "vendor-123"
      matching = build_txn(%{vendor_id: vendor_id})
      other = build_txn(%{vendor_id: "vendor-456"})

      result = Data.filter_by_vendor([matching, other], vendor_id)

      assert length(result) == 1
      assert hd(result).id == matching.id
    end
  end

  # ===========================================================================
  # filter_by_category/2
  # ===========================================================================

  describe "filter_by_category/2" do
    test "returns all transactions when account_id is nil" do
      txns = [build_txn()]
      assert Data.filter_by_category(txns, nil) == txns
    end

    test "returns all transactions when account_id is empty string" do
      txns = [build_txn()]
      assert Data.filter_by_category(txns, "") == txns
    end

    test "matches expense_account_id" do
      acct_id = "acct-expense"
      txn = build_txn(%{expense_account_id: acct_id})

      result = Data.filter_by_category([txn], acct_id)

      assert length(result) == 1
    end

    test "matches revenue_account_id" do
      acct_id = "acct-revenue"
      txn = build_txn(%{revenue_account_id: acct_id})

      result = Data.filter_by_category([txn], acct_id)

      assert length(result) == 1
    end

    test "matches transfer_account_id" do
      acct_id = "acct-transfer"
      txn = build_txn(%{transfer_account_id: acct_id})

      result = Data.filter_by_category([txn], acct_id)

      assert length(result) == 1
    end

    test "does not match unrelated account_id" do
      txn = build_txn(%{expense_account_id: "acct-1"})

      result = Data.filter_by_category([txn], "acct-unrelated")

      assert result == []
    end
  end

  # ===========================================================================
  # sort_transactions/3
  # ===========================================================================

  describe "sort_transactions/3" do
    test "sorts by date descending" do
      old = build_txn(%{posted_at: dt(2025, 1, 1)})
      new = build_txn(%{posted_at: dt(2025, 6, 1)})

      result = Data.sort_transactions([old, new], "date", :desc)

      assert hd(result).id == new.id
    end

    test "sorts by date ascending" do
      old = build_txn(%{posted_at: dt(2025, 1, 1)})
      new = build_txn(%{posted_at: dt(2025, 6, 1)})

      result = Data.sort_transactions([new, old], "date", :asc)

      assert hd(result).id == old.id
    end

    test "sorts by amount descending" do
      small = build_txn(%{amount: Decimal.new("10.00")})
      large = build_txn(%{amount: Decimal.new("500.00")})

      result = Data.sort_transactions([small, large], "amount", :desc)

      assert hd(result).id == large.id
    end

    test "sorts by amount ascending" do
      small = build_txn(%{amount: Decimal.new("10.00")})
      large = build_txn(%{amount: Decimal.new("500.00")})

      result = Data.sort_transactions([large, small], "amount", :asc)

      assert hd(result).id == small.id
    end

    test "sorts by status" do
      posted = build_txn(%{status: :posted})
      excluded = build_txn(%{status: :excluded})

      result = Data.sort_transactions([posted, excluded], "status", :asc)

      assert hd(result).status == :excluded
    end

    test "defaults to date sort for unknown field" do
      old = build_txn(%{posted_at: dt(2025, 1, 1)})
      new = build_txn(%{posted_at: dt(2025, 6, 1)})

      result = Data.sort_transactions([old, new], "unknown_field", :desc)

      assert hd(result).id == new.id
    end
  end

  # ===========================================================================
  # calculate_status_counts/1
  # ===========================================================================

  describe "calculate_status_counts/1" do
    test "returns zero counts for empty list" do
      counts = Data.calculate_status_counts([])

      assert counts == %{pending: 0, posted: 0, excluded: 0, reconciled: 0}
    end

    test "counts transactions by status" do
      txns = [
        build_txn(%{status: :pending}),
        build_txn(%{status: :pending}),
        build_txn(%{status: :posted}),
        build_txn(%{status: :excluded}),
        build_txn(%{status: :reconciled})
      ]

      counts = Data.calculate_status_counts(txns)

      assert counts == %{pending: 2, posted: 1, excluded: 1, reconciled: 1}
    end

    test "ignores unknown statuses" do
      txns = [
        build_txn(%{status: :pending}),
        build_txn(%{status: :unknown_status})
      ]

      counts = Data.calculate_status_counts(txns)

      assert counts.pending == 1
      assert counts.posted == 0
    end
  end

  # ===========================================================================
  # parse_date/2
  # ===========================================================================

  describe "parse_date/2" do
    test "returns default for nil" do
      default = ~D[2025-01-01]
      assert Data.parse_date(nil, default) == default
    end

    test "returns default for empty string" do
      default = ~D[2025-01-01]
      assert Data.parse_date("", default) == default
    end

    test "parses valid ISO8601 date string" do
      assert Data.parse_date("2025-06-15", nil) == ~D[2025-06-15]
    end

    test "returns default for invalid date string" do
      default = ~D[2025-01-01]
      assert Data.parse_date("not-a-date", default) == default
    end
  end

  # ===========================================================================
  # maybe_attach_linked_expenses/3 (non-DB path)
  # ===========================================================================

  describe "maybe_attach_linked_expenses/3 for non-posted statuses" do
    test "adds nil linked documents for excluded status" do
      txns = [build_txn(%{status: :excluded})]

      result = Data.maybe_attach_linked_expenses(txns, "excluded", "tenant-id")

      txn = hd(result)
      assert Map.get(txn, :linked_document) == nil
      assert Map.get(txn, :linked_expense) == nil
      assert Map.get(txn, :linked_sales_receipt) == nil
      assert Map.get(txn, :linked_bank_transfer) == nil
    end

    test "adds nil linked documents for reconciled status" do
      txns = [build_txn(%{status: :reconciled})]

      result = Data.maybe_attach_linked_expenses(txns, "reconciled", "tenant-id")

      txn = hd(result)
      assert Map.has_key?(txn, :linked_document)
      assert Map.has_key?(txn, :linked_expense)
      assert Map.has_key?(txn, :linked_sales_receipt)
      assert Map.has_key?(txn, :linked_bank_transfer)
    end
  end

  describe "transfer_accounts/2" do
    defp account(id, code, type, opts \\ []) do
      %{
        id: id,
        code: code,
        name: "#{code} #{id}",
        account_type: type,
        sub_type: Keyword.get(opts, :sub_type),
        slot: Keyword.get(opts, :slot),
        active: Keyword.get(opts, :active, true)
      }
    end

    test "offers balance sheet accounts, bank accounts first, never the current bank's own account" do
      accounts = [
        account("own", "512", "asset", sub_type: "bank", slot: "bank"),
        account("card", "5121", "asset", sub_type: "bank"),
        account("group", "451", "asset", sub_type: "other_current_asset"),
        account("partner", "455", "liability", sub_type: "other_current_liability"),
        account("capital", "101", "equity", sub_type: "owner_equity"),
        account("group", "451", "asset", sub_type: "other_current_asset")
      ]

      assert Enum.map(Data.transfer_accounts(accounts, "own"), & &1.id) ==
               ["card", "capital", "group", "partner"]
    end

    test "leaves inactive accounts out" do
      accounts = [
        account("old", "455", "liability", active: false),
        account("partner", "4551", "liability")
      ]

      assert Enum.map(Data.transfer_accounts(accounts, nil), & &1.id) == ["partner"]
    end
  end
end
