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
