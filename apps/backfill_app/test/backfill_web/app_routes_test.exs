# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.AppRoutesTest do
  use ExUnit.Case, async: true

  alias Backfill.Platform.AppRoutes

  @route_names ~w(
    invoice
    expense
    payment
    sales_receipt
    customer
    vendor
    item
    quote
    sales_order
    purchase_order
    refund_receipt
    account
    vendor_bill
    vendor_credit
    bill_payment
    credit_memo
    journal_entry
    profit_and_loss
    balance_sheet
  )a

  test "platform app routes resolve to real Phoenix routes" do
    for route_name <- @route_names do
      path =
        route_name
        |> AppRoutes.path!(%{id: "test-id"})
        |> String.split("?")
        |> List.first()

      assert %{plug: _plug} = Phoenix.Router.route_info(BackfillWeb.Router, "GET", path, "host")
    end
  end
end
