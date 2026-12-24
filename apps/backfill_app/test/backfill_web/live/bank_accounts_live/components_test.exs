# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BankAccountsLive.ComponentsTest do
  use BackfillWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.BankAccountsLive.Components

  describe "date_range_filter/1" do
    test "collapses advanced transaction filters on mobile" do
      html =
        render_component(&Components.date_range_filter/1,
          date_from: ~D[2026-01-01],
          date_to: nil,
          transaction_type_filter: "expense",
          customer_filter: nil,
          vendor_filter: nil,
          category_filter: nil,
          customers: [],
          vendors: [],
          expense_accounts: [],
          revenue_accounts: [],
          transfer_accounts: []
        )

      assert html =~ ~s(id="bank-transaction-filters")
      assert html =~ ~s(id="bank-transaction-filters-body")
      assert html =~ "md:hidden"
      assert html =~ "hidden px-4 py-3 md:block"
      assert html =~ "2"
      assert html =~ "Clear"
    end
  end

  describe "transaction_detail_pane/1" do
    for type <- ["credit_card_charge", "credit_card_credit"] do
      test "shows the stored #{type} selection instead of defaulting to Expense" do
        type = unquote(type)

        transaction = %{
          id: Ash.UUID.generate(),
          bank_account_id: Ash.UUID.generate(),
          status: :pending,
          description: "Card transaction",
          source_id: "txn_card",
          amount: Decimal.new("-42.50"),
          currency: "USD",
          posted_at: ~U[2026-01-15 12:00:00Z],
          inserted_at: ~U[2026-01-15 12:00:00Z],
          updated_at: ~U[2026-01-15 12:00:00Z],
          merchant_name: "Merchant",
          reference_number: nil,
          transaction_type: type,
          metadata: %{}
        }

        document =
          render_component(&Components.transaction_detail_pane/1,
            transaction: transaction,
            tenant: %{id: Ash.UUID.generate()},
            actor: nil,
            form: %{"transaction_type" => type},
            active_tab: "overview"
          )
          |> LazyHTML.from_fragment()

        assert document
               |> LazyHTML.query(~s(select[name="transaction_type"] option[selected]))
               |> LazyHTML.attribute("value") == [type]
      end
    end

    test "renders transaction details without inline data quality warnings" do
      transaction = %{
        id: Ash.UUID.generate(),
        bank_account_id: Ash.UUID.generate(),
        status: :pending,
        description: "Large wire transfer",
        source_id: "txn_large_wire",
        amount: Decimal.new("-15000.00"),
        currency: "USD",
        posted_at: ~U[2026-01-15 12:00:00Z],
        inserted_at: ~U[2026-01-15 12:00:00Z],
        updated_at: ~U[2026-01-15 12:00:00Z],
        merchant_name: "Wire Bank",
        reference_number: nil,
        metadata: %{}
      }

      html =
        render_component(&Components.transaction_detail_pane/1,
          transaction: transaction,
          tenant: %{id: Ash.UUID.generate()},
          actor: nil,
          form: %{
            "transaction_type" => "expense",
            "expense_account_id" => nil,
            "revenue_account_id" => nil,
            "transfer_account_id" => nil,
            "customer_id" => nil,
            "vendor_id" => nil,
            "category" => ""
          },
          active_tab: "overview"
        )

      refute html =~ ~s(id="bank-transaction-quality-issues")
      refute html =~ "Data quality issue"
      assert html =~ "Large wire transfer"
    end
  end
end
