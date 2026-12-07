# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.ScopeTest do
  use ExUnit.Case, async: true

  alias Backfill.Accounts.Scope
  alias Backfill.Accounts.User

  describe "for_user/1" do
    test "creates scope with user" do
      user = %User{id: "user-123"}
      scope = Scope.for_user(user)

      assert %Scope{user: ^user} = scope
    end

    test "returns nil for nil user" do
      assert Scope.for_user(nil) == nil
    end
  end
end
