# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.FeatureFlagsTest do
  use Backfill.DataCase, async: false

  alias Backfill.FeatureFlags
  alias Backfill.TenantsFixtures

  defp create_tenant(_context) do
    tenant = TenantsFixtures.tenant_fixture()
    Backfill.Repo.put_tenant(tenant.id)
    on_exit(fn -> Backfill.Repo.clear_tenant() end)
    %{tenant: tenant}
  end

  describe "known_flags/0" do
    test "does not expose retired flags" do
      flags = FeatureFlags.known_flags()
      assert is_map(flags)
      refute Map.has_key?(flags, "company_import")
      refute Map.has_key?(FeatureFlags.known_flags(), "mcp_server")
    end
  end

  describe "enabled?/2" do
    setup :create_tenant

    test "returns false when no override exists", %{tenant: tenant} do
      refute FeatureFlags.enabled?("test_flag", tenant.id)
    end

    test "returns true when override is enabled", %{tenant: tenant} do
      {:ok, _} = FeatureFlags.set_override("test_flag", tenant.id, true)
      assert FeatureFlags.enabled?("test_flag", tenant.id)
    end

    test "returns false when override is explicitly disabled", %{tenant: tenant} do
      {:ok, _} = FeatureFlags.set_override("test_flag", tenant.id, false)
      refute FeatureFlags.enabled?("test_flag", tenant.id)
    end

    test "returns false for unknown flag key", %{tenant: tenant} do
      refute FeatureFlags.enabled?("nonexistent_flag", tenant.id)
    end

    test "returns false for nil inputs" do
      refute FeatureFlags.enabled?(nil, nil)
    end
  end

  describe "set_override/3" do
    setup :create_tenant

    test "creates a new override", %{tenant: tenant} do
      assert {:ok, tf} = FeatureFlags.set_override("test_flag", tenant.id, true)
      assert tf.flag_key == "test_flag"
      assert tf.tenant_id == tenant.id
      assert tf.enabled == true
    end

    test "updates existing override", %{tenant: tenant} do
      {:ok, _} = FeatureFlags.set_override("test_flag", tenant.id, true)
      {:ok, updated} = FeatureFlags.set_override("test_flag", tenant.id, false)
      assert updated.enabled == false
    end

    test "defaults enabled to true", %{tenant: tenant} do
      {:ok, tf} = FeatureFlags.set_override("test_flag", tenant.id)
      assert tf.enabled == true
    end
  end

  describe "remove_override/1" do
    setup :create_tenant

    test "removes an existing override", %{tenant: tenant} do
      {:ok, tf} = FeatureFlags.set_override("test_flag", tenant.id, true)
      assert :ok = FeatureFlags.remove_override(tf)
      refute FeatureFlags.enabled?("test_flag", tenant.id)
    end
  end

  describe "list_overrides/1" do
    setup :create_tenant

    test "returns overrides for a flag key", %{tenant: tenant} do
      {:ok, _} = FeatureFlags.set_override("test_flag", tenant.id, true)
      overrides = FeatureFlags.list_overrides("test_flag")
      assert length(overrides) == 1
      assert hd(overrides).tenant_id == tenant.id
    end

    test "reads overrides across tenants with tenant-scoped RLS queries", %{tenant: tenant} do
      other_tenant = TenantsFixtures.tenant_fixture()

      {:ok, _} = FeatureFlags.set_override("test_flag", tenant.id, true)
      {:ok, _} = FeatureFlags.set_override("test_flag", other_tenant.id, true)

      tenant_ids =
        "test_flag"
        |> FeatureFlags.list_overrides([tenant, other_tenant])
        |> Enum.map(& &1.tenant_id)
        |> Enum.sort()

      assert tenant_ids == Enum.sort([tenant.id, other_tenant.id])
    end

    test "returns empty list when no overrides exist" do
      assert FeatureFlags.list_overrides("test_flag") == []
    end
  end
end
