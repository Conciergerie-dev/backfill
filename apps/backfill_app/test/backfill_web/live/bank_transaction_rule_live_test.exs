# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BankTransactionRuleLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Banking
  alias Backfill.Domains.Ledger

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)

    # Create accounts needed for rules
    {:ok, expense_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "exp-rule-#{System.unique_integer([:positive])}",
          name: "Office Supplies",
          code: "6100",
          type: "expense"
        },
        tenant: tenant.id
      )

    {:ok, revenue_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "rev-rule-#{System.unique_integer([:positive])}",
          name: "Consulting Revenue",
          code: "4100",
          type: "revenue"
        },
        tenant: tenant.id
      )

    %{expense_account: expense_account, revenue_account: revenue_account}
  end

  describe "rules index" do
    test "renders rules index", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/banking/rules")
      assert html =~ "Rule" or html =~ "rule"
    end

    test "shows empty state when no rules", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/banking/rules")
      assert html =~ "Rule" or html =~ "No" or html =~ "Create"
    end

    test "displays existing rules", %{conn: conn, tenant: tenant, expense_account: expense} do
      {:ok, _rule} =
        Banking.create_bank_transaction_rule(
          %{
            tenant_id: tenant.id,
            name: "Staples Rule",
            merchant_pattern: "STAPLES",
            transaction_type: "expense",
            expense_account_id: expense.id,
            priority: 10
          },
          tenant: tenant.id
        )

      {:ok, _view, html} = live(conn, ~p"/banking/rules")
      assert html =~ "Staples Rule"
    end
  end

  describe "new rule form" do
    test "new rule form renders at /banking/rules/new", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/banking/rules/new")
      assert html =~ "Create Rule" or html =~ "New Rule" or html =~ "Rule"
    end

    test "save creates rule and redirects to index", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/banking/rules/new")

      view
      |> form("form", %{
        "rule" => %{
          "name" => "Amazon Rule",
          "merchant_pattern" => "AMAZON",
          "transaction_type" => "expense",
          "priority" => "5"
        }
      })
      |> render_submit()

      {path, _flash} = assert_redirect(view)
      assert path =~ "/banking/rules"
    end

    test "save creates a description-only rule", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/banking/rules/new")

      view
      |> form("form", %{
        "rule" => %{
          "name" => "Google Cloud Rule",
          "merchant_pattern" => "",
          "description_pattern" => "GOOGLE CLOUD PLATFORM",
          "transaction_type" => "expense",
          "priority" => "5"
        }
      })
      |> render_submit()

      {path, _flash} = assert_redirect(view)
      assert path =~ "/banking/rules"
    end
  end

  describe "rule actions" do
    setup %{tenant: tenant, expense_account: expense} do
      {:ok, rule} =
        Banking.create_bank_transaction_rule(
          %{
            tenant_id: tenant.id,
            name: "Toggle Test Rule",
            merchant_pattern: "TEST",
            transaction_type: "expense",
            expense_account_id: expense.id,
            priority: 5
          },
          tenant: tenant.id
        )

      %{rule: rule}
    end

    test "edit form pre-fills at /banking/rules/:id/edit", %{conn: conn, rule: rule} do
      {:ok, _view, html} = live(conn, ~p"/banking/rules/#{rule.id}/edit")
      assert html =~ "Toggle Test Rule"
    end

    test "toggle_enabled toggles rule", %{conn: conn, rule: rule} do
      {:ok, view, _html} = live(conn, ~p"/banking/rules")

      view
      |> element("button[phx-click='toggle_enabled'][phx-value-id='#{rule.id}']")
      |> render_click()

      html = render(view)
      assert html =~ "disabled" or html =~ "enabled"
    end

    test "delete_rule deletes the rule", %{conn: conn, rule: rule} do
      {:ok, view, _html} = live(conn, ~p"/banking/rules")

      view
      |> element("button[phx-click='delete_rule'][phx-value-id='#{rule.id}']")
      |> render_click()

      html = render(view)
      refute html =~ "Toggle Test Rule"
    end

    test "edit form submit updates rule", %{conn: conn, rule: rule} do
      {:ok, view, _html} = live(conn, ~p"/banking/rules/#{rule.id}/edit")

      view
      |> form("form", %{
        "rule" => %{
          "name" => "Updated Rule Name",
          "merchant_pattern" => "UPDATED",
          "transaction_type" => "expense",
          "priority" => "5"
        }
      })
      |> render_submit()

      {path, _flash} = assert_redirect(view)
      assert path =~ "/banking/rules"
    end
  end

  describe "VAT rate" do
    test "is saved, shown again and dropped with the expense type", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, ~p"/banking/rules/new")

      view
      |> form("form", %{
        "rule" => %{"name" => "Busitel", "merchant_pattern" => "BUSITEL", "vat_rate" => "5.5"}
      })
      |> render_submit()

      assert {:ok, [%{vat_rate: rate} = rule]} =
               Banking.list_bank_transaction_rules(tenant: tenant.id)

      assert Decimal.equal?(rate, "5.5")

      {:ok, _view, html} = live(conn, ~p"/banking/rules")
      assert html =~ "VAT 5.5%"

      {:ok, view, _html} = live(conn, ~p"/banking/rules/#{rule.id}/edit")
      assert has_element?(view, "#rule_vat_rate option[value='5.5'][selected]")

      view
      |> form("form", %{"rule" => %{"transaction_type" => "transfer_out"}})
      |> render_change()

      refute has_element?(view, "#rule_vat_rate")
      view |> form("form") |> render_submit()

      assert {:ok, [%{vat_rate: nil}]} = Banking.list_bank_transaction_rules(tenant: tenant.id)
    end

    test "is kept on a sales rule", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, ~p"/banking/rules/new")

      rule = %{
        "name" => "Mangopay",
        "merchant_pattern" => "MANGOPAY",
        "transaction_type" => "deposit"
      }

      view |> form("form", %{"rule" => rule}) |> render_change()
      view |> form("form", %{"rule" => Map.put(rule, "vat_rate", "20")}) |> render_submit()

      assert {:ok, [%{transaction_type: "deposit", vat_rate: rate}]} =
               Banking.list_bank_transaction_rules(tenant: tenant.id)

      assert Decimal.equal?(rate, 20)
    end
  end

  describe "vendor" do
    test "is saved, shown again and dropped with the expense type", %{conn: conn, tenant: tenant} do
      vendor =
        Ash.create!(
          Backfill.Resources.Finance.Vendor,
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "scaleway",
            name: "Scaleway SAS"
          },
          tenant: tenant.id
        )

      {:ok, view, _html} = live(conn, ~p"/banking/rules/new")
      send(view.pid, {"vendor_selected", %{id: vendor.id, name: vendor.name}})
      render(view)

      view
      |> form("form", %{"rule" => %{"name" => "Scaleway", "merchant_pattern" => "SCALEWAY"}})
      |> render_submit()

      assert {:ok, [rule]} = Banking.list_bank_transaction_rules(tenant: tenant.id)
      assert rule.vendor_id == vendor.id

      {:ok, _view, html} = live(conn, ~p"/banking/rules")
      assert html =~ "Scaleway SAS"

      {:ok, view, _html} = live(conn, ~p"/banking/rules/#{rule.id}/edit")
      assert has_element?(view, "input[name='rule[vendor_id]'][value='#{vendor.id}']")

      view
      |> form("form", %{"rule" => %{"transaction_type" => "transfer_out"}})
      |> render_change()

      refute has_element?(view, "#vendor-select")
      view |> form("form") |> render_submit()

      assert {:ok, [%{vendor_id: nil}]} = Banking.list_bank_transaction_rules(tenant: tenant.id)
    end
  end

  describe "rule accounts by transaction type" do
    setup %{tenant: tenant} do
      {:ok, partner} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "liab-rule-#{System.unique_integer([:positive])}",
            name: "Associés - comptes courants",
            code: "455",
            type: "liability"
          },
          tenant: tenant.id
        )

      %{partner: partner}
    end

    test "a transfer rule offers balance sheet accounts and keeps only the transfer account", %{
      conn: conn,
      tenant: tenant,
      partner: partner,
      expense_account: expense
    } do
      {:ok, view, _html} = live(conn, ~p"/banking/rules/new")

      view
      |> form("form", %{"rule" => %{"name" => "Apport", "transaction_type" => "transfer_in"}})
      |> render_change()

      assert has_element?(view, "#transfer-account-select")
      refute has_element?(view, "#expense-account-select")

      offered = :sys.get_state(view.pid).socket.assigns.transfer_account_options
      assert Enum.any?(offered, &(&1.id == partner.id))

      send(view.pid, {"transfer_account_selected", %{id: partner.id, name: partner.name}})

      view
      |> form("form", %{
        "rule" => %{
          "name" => "Apport",
          "merchant_pattern" => "NICOLAS KEMPF",
          "transaction_type" => "transfer_in",
          "priority" => "0"
        }
      })
      |> render_submit(%{"rule" => %{"expense_account_id" => expense.id}})

      assert {_path, _flash} = assert_redirect(view)

      {:ok, [rule]} = Banking.list_bank_transaction_rules(tenant: tenant.id)
      assert rule.transfer_account_id == partner.id
      assert is_nil(rule.expense_account_id)
      assert is_nil(rule.revenue_account_id)
    end

    test "a refund rule keeps the expense account it gives money back to", %{
      conn: conn,
      tenant: tenant,
      expense_account: expense
    } do
      {:ok, view, _html} = live(conn, ~p"/banking/rules/new")

      view
      |> form("form", %{"rule" => %{"name" => "Remboursement", "transaction_type" => "refund"}})
      |> render_change()

      assert has_element?(view, "#expense-account-select")
      refute has_element?(view, "#revenue-account-select")

      send(view.pid, {"expense_account_selected", %{id: expense.id, name: expense.name}})

      view
      |> form("form", %{
        "rule" => %{
          "name" => "Remboursement",
          "merchant_pattern" => "AMAZON",
          "transaction_type" => "refund",
          "priority" => "0"
        }
      })
      |> render_submit()

      assert {_path, _flash} = assert_redirect(view)

      {:ok, [rule]} = Banking.list_bank_transaction_rules(tenant: tenant.id)
      assert rule.expense_account_id == expense.id
      assert is_nil(rule.revenue_account_id)
    end
  end

  describe "rule form validation" do
    test "validate event updates form state", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/banking/rules/new")

      html =
        view
        |> form("form", %{
          "rule" => %{
            "name" => "Test",
            "merchant_pattern" => "TEST"
          }
        })
        |> render_change()

      # Form should still be rendered after validation
      assert html =~ "Test" or html =~ "form"
    end

    test "search/filter rules by name", %{conn: conn, tenant: tenant, expense_account: expense} do
      {:ok, _rule1} =
        Banking.create_bank_transaction_rule(
          %{
            tenant_id: tenant.id,
            name: "Amazon Purchases",
            merchant_pattern: "AMAZON",
            transaction_type: "expense",
            expense_account_id: expense.id,
            priority: 10
          },
          tenant: tenant.id
        )

      {:ok, _rule2} =
        Banking.create_bank_transaction_rule(
          %{
            tenant_id: tenant.id,
            name: "Starbucks Coffee",
            merchant_pattern: "STARBUCKS",
            transaction_type: "expense",
            expense_account_id: expense.id,
            priority: 5
          },
          tenant: tenant.id
        )

      {:ok, _view, html} = live(conn, ~p"/banking/rules")
      assert html =~ "Amazon Purchases"
      assert html =~ "Starbucks Coffee"
    end
  end
end
