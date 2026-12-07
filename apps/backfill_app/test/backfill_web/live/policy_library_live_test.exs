# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.PolicyLibraryLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest
  import Backfill.PoliciesFixtures

  alias Backfill.AccountsFixtures
  alias Backfill.Policies
  alias Backfill.PoliciesFixtures

  setup [:register_and_log_in_user, :ensure_shared_templates]

  describe "tabbed interface" do
    test "renders with category tab by default", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/policies")

      # Verify page title
      assert html =~ "Posting Rules"
      # Verify default tab is category
      assert html =~ "Category Rules"
      assert html =~ "Vendor Rules"
      assert html =~ "Amount Rules"
      assert html =~ "Advanced"
      # Category tab should be active
      assert html =~ "border-primary text-primary"
    end

    test "redirects non-admin tenant members", %{conn: conn} do
      {member, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{role: :member})
      conn = log_in_user(conn, member, tenant, tenant_user)

      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/policies")
    end

    test "can navigate to vendor tab", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/policies?tab=vendor")

      # Check for description text that's always present
      assert html =~ "vendor name patterns"
      assert html =~ "No rules configured yet"
    end

    test "can navigate to amount tab", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/policies?tab=amount")

      # Check for description text that's always present
      assert html =~ "amount thresholds"
      assert html =~ "No rules configured yet"
    end

    test "can navigate to advanced tab", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/policies?tab=advanced")

      assert html =~ "Rule Templates"
    end
  end

  describe "advanced tab - templates and custom policies" do
    test "crafted mutation events leave shared templates unchanged", %{conn: conn, tenant: tenant} do
      template = hd(Policies.list_templates())
      {:ok, view, _html} = live(conn, ~p"/policies?tab=advanced")

      for event <- ["delete", "delete_rule", "toggle_status", "edit_rule"] do
        render_click(view, event, %{"id" => template.id})
        unchanged = Policies.get_policy(tenant.id, template.id)
        assert unchanged.name == template.name
        assert unchanged.status == template.status
        assert unchanged.tenant_id == nil
        assert unchanged.is_template
      end
    end

    test "renders tenant custom policies", %{conn: conn, tenant: tenant} do
      custom_policy_fixture(%{tenant_id: tenant.id, name: "My Custom Policy"})

      {:ok, view, _html} = live(conn, ~p"/policies?tab=advanced")

      html = render(view)
      assert html =~ "My Custom Policy"
    end

    test "renders templates for cloning", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/policies?tab=advanced")

      assert html =~ "Rule Templates"
      assert html =~ "Use Template"
    end

    test "cloning a template creates a custom policy", %{conn: conn, tenant: tenant} do
      template = Policies.list_templates() |> List.first()

      {:ok, view, _html} = live(conn, ~p"/policies?tab=advanced")

      assert {:error, {:live_redirect, %{to: redirect_to}}} =
               view
               |> element("button[phx-value-key=\"#{template.template_key}\"]")
               |> render_click()

      assert redirect_to =~ "/policies/"

      policies = Policies.list_custom_policies(tenant.id)
      assert Enum.any?(policies, &String.contains?(&1.name, template.name))
    end

    test "can toggle policy status", %{conn: conn, tenant: tenant} do
      policy =
        custom_policy_fixture(%{tenant_id: tenant.id, name: "Toggle Test", status: "draft"})

      {:ok, view, _html} = live(conn, ~p"/policies?tab=advanced")

      view
      |> element(~s(button[phx-click="toggle_status"][phx-value-id="#{policy.id}"]))
      |> render_click()

      updated = Policies.get_policy(tenant.id, policy.id)
      assert updated.status == "active"
    end

    test "can delete custom policy", %{conn: conn, tenant: tenant} do
      policy = custom_policy_fixture(%{tenant_id: tenant.id, name: "Delete Test"})

      {:ok, view, _html} = live(conn, ~p"/policies?tab=advanced")

      view
      |> element(~s(button[phx-click="delete"][phx-value-id="#{policy.id}"]))
      |> render_click()

      assert is_nil(Policies.get_policy(tenant.id, policy.id))
    end
  end

  describe "category rules tab" do
    test "shows empty state when no rules", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/policies?tab=category")

      assert html =~ "No rules configured yet"
      assert html =~ "Add Rule"
    end

    test "can show add form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/policies?tab=category")

      html =
        view
        |> element("button[phx-click=\"show_add_form\"]")
        |> render_click()

      assert html =~ "Category Name"
      assert html =~ "Post to Account"
      assert html =~ "Save Rule"
      assert html =~ "Cancel"
    end

    test "can cancel add form", %{conn: conn} do
      {:ok, view, _html} = live(conn, ~p"/policies?tab=category")

      view
      |> element("button[phx-click=\"show_add_form\"]")
      |> render_click()

      html =
        view
        |> element("button[phx-click=\"cancel_form\"]")
        |> render_click()

      refute html =~ "Save Rule"
    end

    test "displays existing category rules", %{conn: conn, tenant: tenant} do
      # Create a category rule
      Policies.create_policy(
        %{
          tenant_id: tenant.id,
          name: "Category: Software",
          policy_type: "custom",
          category: "custom",
          status: "active",
          priority: 100,
          is_template: false,
          policy_config: %{
            "rule_type" => "category_match",
            "conditions" => %{"category" => "Software"},
            "target_account_code" => "5200"
          }
        },
        actor: PoliciesFixtures.policy_actor(tenant.id)
      )

      {:ok, _view, html} = live(conn, ~p"/policies?tab=category")

      assert html =~ "Software"

      # Account code is no longer displayed directly - UI shows account name from target_account_id
    end
  end

  describe "vendor rules tab" do
    test "shows empty state when no rules", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/policies?tab=vendor")

      assert html =~ "No rules configured yet"
    end

    test "displays existing vendor rules", %{conn: conn, tenant: tenant} do
      Policies.create_policy(
        %{
          tenant_id: tenant.id,
          name: "Vendor: AWS",
          policy_type: "custom",
          category: "custom",
          status: "active",
          priority: 100,
          is_template: false,
          policy_config: %{
            "rule_type" => "vendor_match",
            "conditions" => %{"vendor_pattern" => "AWS|Amazon"},
            "target_account_code" => "5300"
          }
        },
        actor: PoliciesFixtures.policy_actor(tenant.id)
      )

      {:ok, _view, html} = live(conn, ~p"/policies?tab=vendor")

      assert html =~ "AWS|Amazon"

      # Account code is no longer displayed directly - UI shows account name from target_account_id
    end
  end

  describe "amount rules tab" do
    test "shows empty state when no rules", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/policies?tab=amount")

      assert html =~ "No rules configured yet"
    end

    test "displays existing amount rules with range", %{conn: conn, tenant: tenant} do
      Policies.create_policy(
        %{
          tenant_id: tenant.id,
          name: "Amount: >= $1000",
          policy_type: "custom",
          category: "custom",
          status: "active",
          priority: 100,
          is_template: false,
          policy_config: %{
            "rule_type" => "amount_threshold",
            "conditions" => %{"min_amount" => 1000, "max_amount" => 5000},
            "target_account_code" => "5400"
          }
        },
        actor: PoliciesFixtures.policy_actor(tenant.id)
      )

      {:ok, _view, html} = live(conn, ~p"/policies?tab=amount")

      assert html =~ "$1000"
      assert html =~ "$5000"

      # Account code is no longer displayed directly - UI shows account name from target_account_id
    end
  end

  describe "rule CRUD operations" do
    test "can delete a rule from category tab", %{conn: conn, tenant: tenant} do
      {:ok, policy} =
        Policies.create_policy(
          %{
            tenant_id: tenant.id,
            name: "Category: ToDelete",
            policy_type: "custom",
            category: "custom",
            status: "active",
            priority: 100,
            is_template: false,
            policy_config: %{
              "rule_type" => "category_match",
              "conditions" => %{"category" => "ToDelete"},
              "target_account_code" => "5200"
            }
          },
          actor: PoliciesFixtures.policy_actor(tenant.id)
        )

      {:ok, view, _html} = live(conn, ~p"/policies?tab=category")

      view
      |> element(~s(button[phx-click="delete_rule"][phx-value-id="#{policy.id}"]))
      |> render_click()

      assert is_nil(Policies.get_policy(tenant.id, policy.id))
    end

    test "can toggle rule status from category tab", %{conn: conn, tenant: tenant} do
      {:ok, policy} =
        Policies.create_policy(
          %{
            tenant_id: tenant.id,
            name: "Category: ToToggle",
            policy_type: "custom",
            category: "custom",
            status: "draft",
            priority: 100,
            is_template: false,
            policy_config: %{
              "rule_type" => "category_match",
              "conditions" => %{"category" => "ToToggle"},
              "target_account_code" => "5200"
            }
          },
          actor: PoliciesFixtures.policy_actor(tenant.id)
        )

      {:ok, view, _html} = live(conn, ~p"/policies?tab=category")

      view
      |> element(~s(button[phx-click="toggle_status"][phx-value-id="#{policy.id}"]))
      |> render_click()

      updated = Policies.get_policy(tenant.id, policy.id)
      assert updated.status == "active"
    end
  end
end
