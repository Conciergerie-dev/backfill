# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Checks.HasPermissionTest do
  use ExUnit.Case, async: true

  alias Backfill.Checks.HasPermission

  describe "match?/3" do
    test "returns false for nil actor" do
      refute HasPermission.match?(nil, %{}, permission: "finance:read")
    end

    test "returns true for system admin" do
      actor = %{is_system_admin: true}
      assert HasPermission.match?(actor, %{}, permission: "finance:read")
      assert HasPermission.match?(actor, %{}, permission: "any:permission")
    end

    test "returns true for admin with any permission" do
      actor = %{role: :admin}
      assert HasPermission.match?(actor, %{}, permission: "finance:read")
      assert HasPermission.match?(actor, %{}, permission: "settings:write")
    end

    test "returns true for member with allowed permission" do
      actor = %{role: :member}
      assert HasPermission.match?(actor, %{}, permission: "finance:read")
      assert HasPermission.match?(actor, %{}, permission: "finance:write")
      assert HasPermission.match?(actor, %{}, permission: "reports:read")
    end

    test "returns false for member with disallowed permission" do
      actor = %{role: :member}
      refute HasPermission.match?(actor, %{}, permission: "settings:write")
      refute HasPermission.match?(actor, %{}, permission: "team:write")
    end

    test "returns false for member actor with empty API client scopes" do
      actor = %{role: :member, scopes: []}
      refute HasPermission.match?(actor, %{}, permission: "finance:read")
      refute HasPermission.match?(actor, %{}, permission: "finance:write")
      refute HasPermission.match?(actor, %{}, permission: "reports:read")
    end

    test "works with nested tenant_user structure" do
      actor = %{tenant_user: %{role: :admin}}
      assert HasPermission.match?(actor, %{}, permission: "finance:write")
    end

    test "raises if permission option is missing" do
      actor = %{role: :admin}

      assert_raise KeyError, fn ->
        HasPermission.match?(actor, %{}, [])
      end
    end
  end

  describe "describe/1" do
    test "returns description with permission" do
      description = HasPermission.describe(permission: "finance:read")
      assert is_binary(description)
      assert String.contains?(description, "finance:read")
    end
  end
end
