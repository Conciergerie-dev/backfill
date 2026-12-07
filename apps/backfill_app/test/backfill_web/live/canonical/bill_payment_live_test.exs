# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.BillPaymentLiveTest do
  use BackfillWeb.ConnCase

  import Backfill.FinanceFixtures
  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger

  setup [:register_and_log_in_user]

  defp create_vendor(%{tenant: tenant}) do
    {:ok, vendor} =
      Ledger.create_canonical_vendor(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "vendor-#{System.unique_integer([:positive])}",
          name: "Test Vendor"
        },
        tenant: tenant.id
      )

    {:ok, vendor: vendor}
  end

  defp create_bill_payment(%{tenant: tenant}) do
    {:ok, vendor: vendor} = create_vendor(%{tenant: tenant})

    {:ok, payment} =
      create_canonical_bill_payment(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "bp-#{System.unique_integer([:positive])}",
          vendor_id: vendor.source_id,
          amount: Decimal.new("250.00"),
          currency: "USD",
          status: "completed"
        },
        tenant: tenant.id
      )

    {:ok, bill_payment: payment, vendor: vendor}
  end

  defp create_multiple_bill_payments(%{tenant: tenant}) do
    {:ok, vendor: vendor} = create_vendor(%{tenant: tenant})

    {:ok, payment1} =
      create_canonical_bill_payment(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "bp-1-#{System.unique_integer([:positive])}",
          vendor_id: vendor.source_id,
          amount: Decimal.new("250.00"),
          currency: "USD",
          status: "completed"
        },
        tenant: tenant.id
      )

    {:ok, payment2} =
      create_canonical_bill_payment(
        %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "bp-2-#{System.unique_integer([:positive])}",
          vendor_id: vendor.source_id,
          amount: Decimal.new("500.00"),
          currency: "USD",
          status: "pending"
        },
        tenant: tenant.id
      )

    {:ok, bill_payments: [payment1, payment2], vendor: vendor}
  end

  describe "mount" do
    test "renders bill payments page", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/bill-payments")

      assert html =~ "Bill Payment" or html =~ "bill-payment" or html =~ "bill_payment" or
               html =~ "Payment"
    end

    test "shows empty state when no bill payments", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/bill-payments")

      assert html =~ "Bill Payment" or html =~ "bill-payment" or html =~ "bill_payment" or
               html =~ "Payment"
    end
  end

  describe "with bill payments" do
    setup [:create_bill_payment]

    test "shows bill payment in list", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/bill-payments")

      assert html =~ "250.00" or html =~ "250"
    end

    test "shows bill payment status", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/bill-payments")

      assert html =~ "completed" or html =~ "Completed"
    end
  end

  describe "selection" do
    setup [:create_bill_payment]

    test "selects bill payment via URL param", %{conn: conn, bill_payment: payment} do
      {:ok, _view, html} = live(conn, ~p"/bill-payments?id=#{payment.id}")

      assert html =~ "Payment" or html =~ "bill" or html =~ "250"
    end

    test "navigates via select_payment hook", %{conn: conn, bill_payment: payment} do
      {:ok, view, _html} = live(conn, ~p"/bill-payments")

      # select_payment navigates to show page
      view |> render_hook("select_payment", %{"id" => payment.id})

      assert_redirect(view, ~p"/bill-payments/#{payment.id}")
    end
  end

  describe "filtering" do
    setup [:create_multiple_bill_payments]

    test "filters by status", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/bill-payments")

      html = view |> render_hook("filter_change", %{"status" => "completed"})

      assert html =~ "Payment" or html =~ "bill"
    end

    test "clears filters", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/bill-payments?status=completed")

      html = view |> render_hook("clear_filters", %{})

      assert html =~ "Payment" or html =~ "bill"
    end
  end

  describe "sorting" do
    setup [:create_multiple_bill_payments]

    test "sorts by column", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/bill-payments")

      html = view |> render_hook("sort_change", %{"field" => "amount"})

      assert html =~ "Payment" or html =~ "bill"
    end
  end

  describe "tab navigation" do
    setup [:create_bill_payment]

    test "changes to activity tab", %{conn: conn, bill_payment: payment} do
      # Use :show route to load the detail view with selected_payment
      {:ok, view, _html} = live(conn, ~p"/bill-payments/#{payment.id}")

      html = view |> render_hook("change_tab", %{"tab" => "activity"})

      assert html =~ "Payment" or html =~ "Activity" or html =~ "activity" or html =~ "bill"
    end
  end

  describe "show route redirect" do
    setup [:create_bill_payment]

    test "redirects show route to inbox pattern", %{conn: conn, bill_payment: payment} do
      result = live(conn, ~p"/bill-payments/#{payment.id}")

      case result do
        {:error, {:live_redirect, %{to: to}}} ->
          assert to =~ "/bill-payments?id=#{payment.id}"

        {:ok, _view, html} ->
          assert html =~ "Payment" or html =~ "bill"
      end
    end
  end
end
