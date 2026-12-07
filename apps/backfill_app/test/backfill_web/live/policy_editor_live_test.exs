# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.PolicyEditorLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest
  import Backfill.PoliciesFixtures

  alias Backfill.AccountsFixtures
  alias Backfill.Policies

  setup [:register_and_log_in_user, :ensure_shared_templates]

  describe "new policy" do
    test "renders new policy form", %{conn: conn, tenant: _tenant} do
      {:ok, _view, html} = live(conn, ~p"/policies/new")

      assert html =~ "Create Rule"
      assert html =~ "Basic Info"
      assert html =~ "Configuration"
    end

    test "redirects non-admin tenant members", %{conn: conn} do
      {member, tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{role: :member})
      conn = log_in_user(conn, member, tenant, tenant_user)

      assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/policies/new")
    end

    test "ignores tenant_id query parameter when creating", %{conn: conn, tenant: tenant} do
      {_other_user, other_tenant, _other_tenant_user} =
        AccountsFixtures.user_with_tenant_fixture()

      {:ok, view, _html} = live(conn, "/policies/new?tenant_id=#{other_tenant.id}")

      assert {:error, {:live_redirect, %{to: redirect_to}}} =
               view
               |> form("#policy-form", %{
                 "accounting_policy" => %{
                   "name" => "Tenant Override Attempt",
                   "category" => "custom",
                   "status" => "draft"
                 }
               })
               |> render_submit()

      assert redirect_to =~ "/policies"

      assert Enum.any?(
               Policies.list_custom_policies(tenant.id),
               &(&1.name == "Tenant Override Attempt")
             )

      refute Enum.any?(
               Policies.list_custom_policies(other_tenant.id),
               &(&1.name == "Tenant Override Attempt")
             )
    end
  end

  describe "edit policy" do
    test "shared templates cannot be opened in the editor", %{conn: conn, tenant: tenant} do
      template = hd(Policies.list_templates())

      assert {:error, {:live_redirect, %{to: "/policies"}}} =
               live(conn, ~p"/policies/#{template.id}/edit")

      assert Policies.get_policy(tenant.id, template.id).name == template.name
    end

    test "renders edit form for existing policy", %{conn: conn, tenant: tenant} do
      policy = custom_policy_fixture(%{tenant_id: tenant.id, name: "Test Policy"})

      {:ok, _view, html} = live(conn, ~p"/policies/#{policy.id}/edit")

      assert html =~ "Edit Rule"
      assert html =~ "Test Policy"
    end

    test "does not load another tenant policy via tenant_id query parameter", %{
      conn: conn,
      tenant: tenant
    } do
      {_other_user, other_tenant, _other_tenant_user} =
        AccountsFixtures.user_with_tenant_fixture()

      other_policy =
        custom_policy_fixture(%{tenant_id: other_tenant.id, name: "Victim Tenant Policy"})

      assert {:error, {:live_redirect, %{to: "/policies"}}} =
               live(conn, "/policies/#{other_policy.id}/edit?tenant_id=#{other_tenant.id}")

      refute Enum.any?(
               Policies.list_custom_policies(tenant.id),
               &(&1.name == "Victim Tenant Policy")
             )
    end

    test "can navigate between tabs", %{conn: conn, tenant: tenant} do
      policy = custom_policy_fixture(%{tenant_id: tenant.id, name: "Test Policy"})

      {:ok, view, _html} = live(conn, ~p"/policies/#{policy.id}/edit")

      # Click Configuration tab
      html =
        view
        |> element("button", "Configuration")
        |> render_click()

      assert html =~ "Rule Configuration"

      # Click Account Mappings tab
      html =
        view
        |> element("button", "Account Mappings")
        |> render_click()

      assert html =~ "GL Account Mappings"

      # Click Preview tab
      html =
        view
        |> element("button", "Preview")
        |> render_click()

      assert html =~ "Rule Preview"
    end
  end

  describe "save policy" do
    test "creates new policy with valid data", %{conn: conn, tenant: tenant} do
      {:ok, view, _html} = live(conn, ~p"/policies/new")

      assert {:error, {:live_redirect, %{to: redirect_to}}} =
               view
               |> form("#policy-form", %{
                 "accounting_policy" => %{
                   "name" => "New Test Policy",
                   "description" => "A test policy",
                   "category" => "custom",
                   "status" => "draft"
                 }
               })
               |> render_submit()

      assert redirect_to =~ "/policies"

      # Verify the policy was created
      policies = Policies.list_custom_policies(tenant.id)
      assert Enum.any?(policies, &(&1.name == "New Test Policy"))
    end

    test "updates existing policy", %{conn: conn, tenant: tenant} do
      policy = custom_policy_fixture(%{tenant_id: tenant.id, name: "Original Name"})

      {:ok, view, _html} = live(conn, ~p"/policies/#{policy.id}/edit")

      view
      |> form("#policy-form", %{
        "accounting_policy" => %{"name" => "Updated Name"}
      })
      |> render_submit()

      updated = Policies.get_policy(tenant.id, policy.id)
      assert updated.name == "Updated Name"
    end
  end
end
