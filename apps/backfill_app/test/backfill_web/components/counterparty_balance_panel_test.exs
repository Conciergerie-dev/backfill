# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.CounterpartyBalancePanelTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias Backfill.Ledger.Queries.CounterpartyBalances
  alias BackfillWeb.Components.CounterpartyBalancePanel

  test "renders each currency and never labels a mixed total as the preferred currency" do
    balance =
      CounterpartyBalances.summarize(
        [
          %{
            currency: "USD",
            total_invoiced: Decimal.new(100),
            total_paid: Decimal.new(0),
            balance_due: Decimal.new(100)
          },
          %{
            currency: "EUR",
            total_invoiced: Decimal.new(100),
            total_paid: Decimal.new(0),
            balance_due: Decimal.new(100)
          }
        ],
        [%{currency: "EUR", unapplied_credits: Decimal.new(20)}],
        :total_invoiced
      )

    html =
      render_component(&CounterpartyBalancePanel.balance_panel/1,
        id: "ar-balance",
        title: "Accounts Receivable",
        balance: balance,
        default_currency: "USD",
        open_count: 2,
        open_label: "Open Invoices"
      )

    document = LazyHTML.from_fragment(html)

    assert document
           |> LazyHTML.query("#ar-balance-USD [data-balance=net]")
           |> LazyHTML.text()
           |> String.trim() ==
             "$100.00"

    assert document
           |> LazyHTML.query("#ar-balance-EUR [data-balance=net]")
           |> LazyHTML.text()
           |> String.trim() ==
             "€80.00"
  end

  test "empty balances display zero in the preferred currency" do
    html =
      render_component(&CounterpartyBalancePanel.balance_panel/1,
        id: "ap-balance",
        title: "Accounts Payable",
        balance: CounterpartyBalances.summarize([], [], :total_billed),
        default_currency: "USD",
        open_count: 0,
        open_label: "Open Bills"
      )

    assert html
           |> LazyHTML.from_fragment()
           |> LazyHTML.query("#ap-balance-USD [data-balance=net]")
           |> LazyHTML.text()
           |> String.trim() == "$0.00"
  end
end
