# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.ContextTest do
  use Backfill.DataCase

  import ExUnit.Assertions

  alias Backfill.Repo
  alias Backfill.Workers.Context

  describe "current_tenant/0" do
    test "returns current tenant ID when set" do
      tenant_id = Ecto.UUID.generate()
      Repo.put_tenant(tenant_id)

      assert Context.current_tenant() == tenant_id
    end

    test "returns nil when tenant context is cleared" do
      tenant_id = Ecto.UUID.generate()
      Repo.put_tenant(tenant_id)
      Repo.clear_tenant()

      assert Context.current_tenant() == nil
    end

    test "returns nil when no tenant has been set" do
      Repo.clear_tenant()

      assert Context.current_tenant() == nil
    end
  end

  describe "with_tenant/2" do
    test "executes function with temporary tenant context" do
      tenant_1 = Ecto.UUID.generate()
      tenant_2 = Ecto.UUID.generate()

      # Set initial tenant
      Repo.put_tenant(tenant_1)
      Process.put(:current_tenant, tenant_1)
      assert Context.current_tenant() == tenant_1

      # Execute with different tenant
      result =
        Context.with_tenant(tenant_2, fn ->
          assert Context.current_tenant() == tenant_2
          assert Process.get(:current_tenant) == tenant_2
          :ok
        end)

      # Context should be restored
      assert result == :ok
      assert Context.current_tenant() == tenant_1
      assert Process.get(:current_tenant) == tenant_1
    end

    test "restores previous tenant even if function raises" do
      tenant_1 = Ecto.UUID.generate()
      tenant_2 = Ecto.UUID.generate()

      Repo.put_tenant(tenant_1)
      Process.put(:current_tenant, tenant_1)

      assert_raise RuntimeError, "test error", fn ->
        Context.with_tenant(tenant_2, fn ->
          assert Context.current_tenant() == tenant_2
          assert Process.get(:current_tenant) == tenant_2
          raise "test error"
        end)
      end

      # Context should still be restored
      assert Context.current_tenant() == tenant_1
      assert Process.get(:current_tenant) == tenant_1
    end

    test "clears tenant context when passed nil" do
      tenant_id = Ecto.UUID.generate()
      Repo.put_tenant(tenant_id)
      Process.put(:current_tenant, tenant_id)

      Context.with_tenant(nil, fn ->
        assert Context.current_tenant() == nil
        assert Process.get(:current_tenant) == nil
      end)

      # Original context should be restored
      assert Context.current_tenant() == tenant_id
      assert Process.get(:current_tenant) == tenant_id
    end

    test "restores nil context when starting with no tenant" do
      Repo.clear_tenant()
      tenant_id = Ecto.UUID.generate()

      Context.with_tenant(tenant_id, fn ->
        assert Context.current_tenant() == tenant_id
      end)

      # Should restore to nil
      assert Context.current_tenant() == nil
    end

    test "returns the result of the function" do
      tenant_id = Ecto.UUID.generate()
      Repo.put_tenant(tenant_id)

      result =
        Context.with_tenant(tenant_id, fn ->
          {:ok, "test result"}
        end)

      assert result == {:ok, "test result"}
    end
  end
end
