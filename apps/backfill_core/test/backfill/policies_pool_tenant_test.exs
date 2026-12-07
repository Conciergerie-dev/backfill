# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.PoliciesPoolTenantTest do
  use ExUnit.Case, async: false

  alias Backfill.Accounts
  alias Backfill.Actor
  alias Backfill.Policies
  alias Backfill.Repo

  @tenant_a "20000000-0000-0000-0000-000000000001"
  @tenant_b "20000000-0000-0000-0000-000000000002"
  @user_id "20000000-0000-0000-0000-000000000003"

  setup do
    options =
      Repo.config()
      |> Keyword.merge(
        name: nil,
        pool: DBConnection.ConnectionPool,
        pool_size: 1,
        after_connect: &__MODULE__.prepare_connection/1
      )

    repo = start_supervised!({Repo, options})
    previous_repo = Repo.put_dynamic_repo(repo)
    previous_tenant = Process.delete(:current_tenant)

    on_exit(fn ->
      Repo.put_dynamic_repo(previous_repo)
      if previous_tenant, do: Process.put(:current_tenant, previous_tenant)
    end)

    :ok
  end

  # Shadow the real schemas on one ordinary pooled connection. All fixture data
  # disappears with the connection; no sandbox transaction can retain SET LOCAL.
  def prepare_connection(connection) do
    Postgrex.query!(
      connection,
      "CREATE TEMP TABLE users (LIKE public.users INCLUDING DEFAULTS)",
      []
    )

    Postgrex.query!(
      connection,
      """
      INSERT INTO users (id, email, is_system_admin, inserted_at, updated_at)
      VALUES ($1::text::uuid, 'policy-pool-admin@example.com', true, now(), now())
      """,
      [@user_id]
    )

    Postgrex.query!(
      connection,
      "CREATE TEMP TABLE accounting_policies (LIKE public.accounting_policies INCLUDING DEFAULTS)",
      []
    )

    Postgrex.query!(connection, "ALTER TABLE accounting_policies ENABLE ROW LEVEL SECURITY", [])
    Postgrex.query!(connection, "ALTER TABLE accounting_policies FORCE ROW LEVEL SECURITY", [])

    Postgrex.query!(
      connection,
      """
      CREATE POLICY tenant_isolation ON accounting_policies
      USING (tenant_id::text = current_setting('app.current_tenant', true))
      WITH CHECK (tenant_id::text = current_setting('app.current_tenant', true))
      """,
      []
    )

    Postgrex.query!(connection, "GRANT SELECT ON users TO backfill_app", [])

    Postgrex.query!(
      connection,
      "GRANT SELECT, INSERT, UPDATE, DELETE ON accounting_policies TO backfill_app",
      []
    )

    Postgrex.query!(connection, "SET ROLE backfill_app", [])
    :ok
  end

  test "policy writes retain their tenant through real restricted-role transactions" do
    assert Repo.query!(
             "SELECT rolsuper, rolbypassrls FROM pg_roles WHERE rolname = current_user",
             []
           ).rows == [[false, false]]

    actor = Actor.new(Accounts.get_user!(@user_id), %{id: @tenant_a}, nil)
    Process.put(:current_tenant, @tenant_b)
    assert Repo.current_tenant_id() == nil

    assert {:ok, policy} =
             Policies.create_policy(
               %{tenant_id: @tenant_a, name: "Pool-scoped rule", policy_type: "custom"},
               actor: actor
             )

    assert policy.tenant_id == @tenant_a
    assert Repo.current_tenant_id() == nil
    assert Process.get(:current_tenant) == @tenant_b
    assert Policies.get_policy(@tenant_a, policy.id).name == "Pool-scoped rule"
    assert Policies.get_policy(@tenant_b, policy.id) == nil

    assert {:ok, updated} =
             Policies.update_policy(policy, %{name: "Updated pool rule"}, actor: actor)

    assert Repo.current_tenant_id() == nil
    assert Policies.get_policy(@tenant_a, policy.id).name == "Updated pool rule"

    assert {:ok, deleted} = Policies.delete_policy(updated, actor: actor)
    assert deleted.id == policy.id
    assert Repo.current_tenant_id() == nil
    assert Policies.get_policy(@tenant_a, policy.id) == nil
  end

  test "a later caller cannot reuse the policy writer's SQL tenant scope" do
    user = Accounts.get_user!(@user_id)
    actor = Actor.new(user, %{id: @tenant_a}, nil)

    assert {:ok, policy} =
             Policies.create_policy(
               %{tenant_id: @tenant_a, name: "Private rule", policy_type: "custom"},
               actor: actor
             )

    Process.delete(:current_tenant)
    assert Repo.query!("SELECT id FROM accounting_policies", []).rows == []

    other_actor = Actor.new(user, %{id: @tenant_b}, nil)

    assert {:error, :forbidden} =
             Policies.update_policy(policy, %{name: "Cross-tenant edit"}, actor: other_actor)

    assert {:error, :forbidden} = Policies.delete_policy(policy, actor: other_actor)
    assert Policies.get_policy(@tenant_a, policy.id).name == "Private rule"
  end
end
