# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Checks.TenantMatchTest do
  @moduledoc """
  Tests for the TenantMatch policy check — both unit tests for filter/3
  expression generation and integration tests for reads on Tenant and
  tenant-scoped resources.
  """
  use Backfill.DataCase, async: true

  alias Backfill.AccountsFixtures
  alias Backfill.Checks.TenantMatch
  alias Backfill.Domains.Inbox
  alias Backfill.Resources.Inbox.Task, as: InboxTask
  alias Backfill.Resources.Tenant
  alias Backfill.Tenants

  import Ash.Expr

  describe "filter/3 expression generation" do
    setup do
      {_user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      %{tenant: tenant, actor: actor}
    end

    test "generates tenant_id filter for resources with tenant_id attribute", %{actor: actor} do
      context = %{resource: InboxTask}
      result = TenantMatch.filter(actor, context, [])

      # Should produce a filter expression, not false
      refute result == expr(false)
    end

    test "generates id filter for Tenant resource (no tenant_id attribute)", %{actor: actor} do
      context = %{resource: Tenant}
      result = TenantMatch.filter(actor, context, [])

      # Tenant resource has no tenant_id — should filter by id instead
      refute result == expr(false)
    end

    test "returns false for actor without tenant" do
      actor = %{name: "no tenant"}
      context = %{resource: InboxTask}
      result = TenantMatch.filter(actor, context, [])

      assert result == expr(false)
    end

    test "returns false for nil actor" do
      context = %{resource: InboxTask}
      result = TenantMatch.filter(nil, context, [])

      assert result == expr(false)
    end
  end

  describe "integration: reads on Tenant resource with policy active" do
    setup do
      {_user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      %{tenant: tenant, actor: actor}
    end

    test "actor can read their own tenant", %{tenant: tenant, actor: actor} do
      results =
        Tenant
        |> Ash.Query.for_read(:read, %{}, actor: actor, tenant: tenant.id)
        |> Ash.read!()

      tenant_ids = Enum.map(results, & &1.id)
      assert tenant.id in tenant_ids
    end

    test "actor cannot read a different tenant", %{actor: actor} do
      # Create a second tenant that belongs to a different org
      {_user2, tenant_b, _tu2, _actor2} = AccountsFixtures.admin_fixture()

      results =
        Tenant
        |> Ash.Query.for_read(:read, %{}, actor: actor, tenant: tenant_b.id)
        |> Ash.read!()

      tenant_ids = Enum.map(results, & &1.id)
      refute tenant_b.id in tenant_ids
    end

    test "does not crash during Tenant update with policy active", %{
      tenant: tenant
    } do
      # This is the regression test for the original Sentry crash (MatchError on Tenant update)
      assert {:ok, updated} =
               Tenants.update_tenant(tenant, %{name: "Updated Name #{System.unique_integer()}"})

      assert updated.name =~ "Updated Name"
    end
  end

  describe "integration: reads on tenant-scoped resource" do
    setup do
      {_user, tenant, _tenant_user, actor} = AccountsFixtures.admin_fixture()
      %{tenant: tenant, actor: actor}
    end

    test "actor can read tasks in their tenant", %{tenant: tenant, actor: actor} do
      {:ok, task} =
        Inbox.create_task(
          %{
            tenant_id: tenant.id,
            task_type: :import_error,
            title: "Readable task",
            description: "Should be visible"
          },
          tenant: tenant.id
        )

      results =
        InboxTask
        |> Ash.Query.for_read(:read, %{}, actor: actor, tenant: tenant.id)
        |> Ash.read!()

      task_ids = Enum.map(results, & &1.id)
      assert task.id in task_ids
    end

    test "actor gets empty results for other tenant's tasks", %{tenant: tenant_a, actor: actor_a} do
      # Create a task in a different tenant
      {_user_b, tenant_b, _tu_b, _actor_b} = AccountsFixtures.admin_fixture()

      {:ok, task_b} =
        Inbox.create_task(
          %{
            tenant_id: tenant_b.id,
            task_type: :import_error,
            title: "Other tenant task",
            description: "Should not be visible"
          },
          tenant: tenant_b.id
        )

      results =
        InboxTask
        |> Ash.Query.for_read(:read, %{}, actor: actor_a, tenant: tenant_a.id)
        |> Ash.read!()

      task_ids = Enum.map(results, & &1.id)
      refute task_b.id in task_ids
    end
  end
end
