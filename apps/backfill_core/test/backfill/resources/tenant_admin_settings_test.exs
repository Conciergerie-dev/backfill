# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.TenantAdminSettingsTest do
  use Backfill.DataCase, async: true

  import Backfill.AccountsFixtures
  import Backfill.TenantsFixtures

  alias Backfill.Tenants

  describe "update_tenant/3 admin settings" do
    test "members can update ordinary fields but not admin-only dashboard config" do
      tenant = tenant_fixture()
      {_admin_user, _tenant, _admin_tenant_user, admin_actor} = admin_fixture(%{tenant: tenant})

      {_member_user, _tenant, _member_tenant_user, member_actor} =
        member_fixture(%{tenant: tenant})

      assert {:ok, updated} =
               Tenants.update_tenant(
                 tenant,
                 %{name: "Updated #{System.unique_integer([:positive])}"},
                 actor: member_actor
               )

      assert updated.name =~ "Updated"

      assert {:error, %Ash.Error.Forbidden{}} =
               Tenants.update_tenant(
                 updated,
                 %{dashboard_config: %{"audit_log" => false}},
                 actor: member_actor
               )

      assert {:ok, admin_updated} =
               Tenants.update_tenant(
                 updated,
                 %{dashboard_config: %{"audit_log" => false}},
                 actor: admin_actor
               )

      assert admin_updated.dashboard_config == %{"audit_log" => false}
    end

    test "admin mixed ordinary and admin setting attrs are split across authorized actions" do
      tenant = tenant_fixture()
      {_admin_user, _tenant, _admin_tenant_user, admin_actor} = admin_fixture(%{tenant: tenant})

      assert {:ok, updated} =
               Tenants.update_tenant(
                 tenant,
                 %{
                   name: "Mixed #{System.unique_integer([:positive])}",
                   dashboard_config: %{"audit_log" => false}
                 },
                 actor: admin_actor
               )

      assert updated.name =~ "Mixed"
      assert updated.dashboard_config == %{"audit_log" => false}
    end

    test "roles without finance write cannot use non-primary tenant update actions" do
      tenant = tenant_fixture()

      {_accountant_user, _tenant, _accountant_tenant_user, accountant_actor} =
        user_with_role_fixture(:accountant, %{tenant: tenant})

      assert {:error, %Ash.Error.Forbidden{}} =
               Tenants.set_closing_date(
                 tenant,
                 %{books_closed_through: Date.utc_today()},
                 actor: accountant_actor
               )
    end
  end
end
