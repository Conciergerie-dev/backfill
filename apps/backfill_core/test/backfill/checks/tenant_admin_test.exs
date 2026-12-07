# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Checks.TenantAdminTest do
  use ExUnit.Case, async: true

  alias Backfill.Checks.TenantAdmin

  describe "match?/3" do
    test "returns false for nil actor" do
      refute TenantAdmin.match?(nil, %{}, [])
    end

    test "returns true for system admin" do
      actor = %{is_system_admin: true}
      assert TenantAdmin.match?(actor, %{}, [])
    end

    test "returns true for admin role" do
      actor = %{role: :admin}
      assert TenantAdmin.match?(actor, %{}, [])
    end

    test "returns true for nested admin tenant_user" do
      actor = %{tenant_user: %{role: :admin}}
      assert TenantAdmin.match?(actor, %{}, [])
    end

    test "returns false for member role" do
      actor = %{role: :member}
      refute TenantAdmin.match?(actor, %{}, [])
    end

    test "returns false for nested member tenant_user" do
      actor = %{tenant_user: %{role: :member}}
      refute TenantAdmin.match?(actor, %{}, [])
    end

    test "returns false for actor without role" do
      actor = %{name: "test"}
      refute TenantAdmin.match?(actor, %{}, [])
    end
  end

  describe "describe/1" do
    test "returns description string" do
      description = TenantAdmin.describe([])
      assert is_binary(description)
      assert String.contains?(description, "admin")
    end
  end
end
