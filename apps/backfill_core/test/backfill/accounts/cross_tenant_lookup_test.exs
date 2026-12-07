# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Accounts.CrossTenantLookupTest do
  use Backfill.DataCase, async: true

  alias Backfill.Accounts
  import Backfill.AccountsFixtures

  test "native memberships load company context without a prior tenant selection" do
    {user, tenant, membership} = user_with_tenant_fixture()
    Repo.clear_tenant()

    assert {:ok, [result]} = Accounts.list_tenant_users_for_user(user.id)
    assert result.id == membership.id
    assert result.tenant.id == tenant.id
  end

  test "membership lookup cannot return another identity's companies" do
    {user, _, _} = user_with_tenant_fixture()
    {other, _, other_membership} = user_with_tenant_fixture()
    Repo.clear_tenant()

    assert {:ok, memberships} = Accounts.list_tenant_users_for_user(user.id)
    refute Enum.any?(memberships, &(&1.id == other_membership.id))
    assert {:ok, [membership]} = Accounts.list_tenant_users_for_user(other.id)
    assert membership.id == other_membership.id
    assert {:ok, []} = Accounts.list_tenant_users_for_user(Ecto.UUID.generate())
  end
end
