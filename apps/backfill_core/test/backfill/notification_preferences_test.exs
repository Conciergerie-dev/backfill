# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.NotificationPreferencesTest do
  use Backfill.DataCase, async: false

  import Backfill.AccountsFixtures
  import Backfill.TenantsFixtures

  alias Backfill.NotificationPreferences
  alias Backfill.Repo

  describe "defaults" do
    test "daily digest defaults off for viewers" do
      {user, tenant, _tenant_user, actor} =
        user_with_role_fixture(:viewer, %{tenant: tenant_fixture()})

      Repo.put_tenant(tenant.id)

      {:ok, preferences} =
        NotificationPreferences.list_effective(tenant.id, user.id, :viewer, actor: actor)

      daily = Enum.find(preferences, &(&1.category == :digest_daily))
      weekly = Enum.find(preferences, &(&1.category == :digest_weekly))

      refute daily.email_enabled
      assert weekly.email_enabled
    end

    test "unsupported email categories cannot enable delivery" do
      tenant = tenant_fixture()
      {user, _membership} = add_user_to_tenant(tenant)

      for category <- [:billing, :lifecycle, :product, :unknown] do
        refute NotificationPreferences.email_enabled?(tenant.id, user.id, category)

        assert_raise ArgumentError, fn ->
          NotificationPreferences.set_email_enabled(tenant.id, user.id, category, true)
        end
      end
    end
  end

  describe "set_email_enabled/5" do
    test "persists a user's own preference with actor authorization" do
      {user, tenant, _tenant_user, actor} =
        user_with_role_fixture(:viewer, %{tenant: tenant_fixture()})

      Repo.put_tenant(tenant.id)

      assert NotificationPreferences.email_enabled?(tenant.id, user.id, :digest_weekly)

      assert {:ok, preference} =
               NotificationPreferences.set_email_enabled(
                 tenant.id,
                 user.id,
                 :digest_weekly,
                 false,
                 actor: actor
               )

      assert preference.email_enabled == false
      refute NotificationPreferences.email_enabled?(tenant.id, user.id, :digest_weekly)
    end
  end

  describe "unsubscribe tokens" do
    test "round trips tenant, user, and category" do
      tenant = tenant_fixture()
      {user, _tenant, _tenant_user} = user_with_tenant_fixture(%{tenant: tenant})

      token = NotificationPreferences.unsubscribe_token(tenant.id, user.id, :digest_weekly)

      assert {:ok, payload} = NotificationPreferences.verify_unsubscribe_token(token)
      assert payload.tenant_id == tenant.id
      assert payload.user_id == user.id
      assert payload.category == :digest_weekly
    end

    test "an unsubscribe token disables weekly digests" do
      tenant = tenant_fixture()
      {user, _tenant, _tenant_user} = user_with_tenant_fixture(%{tenant: tenant})
      token = NotificationPreferences.unsubscribe_token(tenant.id, user.id, :digest_weekly)

      assert {:ok, preference} = NotificationPreferences.unsubscribe_with_token(token)
      refute preference.email_enabled
      refute NotificationPreferences.email_enabled?(tenant.id, user.id, :digest_weekly)
    end
  end
end
