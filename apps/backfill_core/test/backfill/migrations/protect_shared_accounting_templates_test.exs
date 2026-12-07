# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Migrations.ProtectSharedAccountingTemplatesTest do
  use Backfill.DataCase, async: false

  @moduletag maintenance_sandbox: :app

  import Backfill.PoliciesFixtures
  import Backfill.TenantsFixtures

  alias Backfill.Policies

  test "a failed maintenance statement restores the application role and rolls back its DDL" do
    assert {:ok, :checked} =
             Repo.transaction(fn ->
               assert Repo.query!("SELECT current_user").rows == [["backfill_app"]]

               error =
                 assert_raise Postgrex.Error, fn ->
                   with_maintenance_role(fn ->
                     Repo.query!("CREATE TEMP TABLE maintenance_role_probe (id integer)")
                     Repo.query!("SELECT 1 / 0")
                   end)
                 end

               assert error.postgres.code == :division_by_zero

               assert Repo.query!(
                        "SELECT current_user, to_regclass('pg_temp.maintenance_role_probe')"
                      ).rows ==
                        [["backfill_app", nil]]

               :checked
             end)
  end

  test "application connections can read and clone shared templates but cannot modify them" do
    tenant = tenant_fixture()
    other_tenant = tenant_fixture()
    with_maintenance_role(fn -> Policies.sync_templates!() end)
    template = hd(Policies.list_templates())
    own_rule = custom_policy_fixture(%{tenant_id: tenant.id})
    other_rule = custom_policy_fixture(%{tenant_id: other_tenant.id})

    assert Repo.query!(
             "SELECT relrowsecurity, relforcerowsecurity FROM pg_class WHERE oid = 'accounting_policies'::regclass",
             []
           ).rows == [[true, true]]

    Repo.with_tenant(tenant.id, fn ->
      assert Policies.get_policy(tenant.id, template.id).id == template.id
      assert Policies.get_policy(tenant.id, other_rule.id) == nil

      for verb <- [
            "UPDATE accounting_policies SET name = 'changed'",
            "DELETE FROM accounting_policies"
          ] do
        assert Repo.query!(verb <> " WHERE id = $1::text::uuid", [template.id]).num_rows ==
                 0

        assert Repo.query!(verb <> " WHERE id = $1::text::uuid", [other_rule.id]).num_rows ==
                 0
      end

      for target_tenant <- [nil, other_tenant.id] do
        assert {:error, %Postgrex.Error{postgres: %{code: :insufficient_privilege}}} =
                 Repo.query(
                   "UPDATE accounting_policies SET tenant_id = $1::text::uuid WHERE id = $2::text::uuid",
                   [target_tenant, own_rule.id],
                   mode: :savepoint
                 )
      end

      assert {:error, %Postgrex.Error{postgres: %{code: :insufficient_privilege}}} =
               Repo.query(
                 """
                 INSERT INTO accounting_policies (id, tenant_id, name, policy_type, is_template, template_key, inserted_at, updated_at)
                 VALUES (gen_random_uuid(), NULL, 'Untrusted shared template', 'template', true, 'untrusted', now(), now())
                 """,
                 [],
                 mode: :savepoint
               )

      actor = policy_actor(tenant.id)

      assert {:ok, cloned} =
               Policies.clone_template(template.id, tenant.id, "RLS clone", actor: actor)

      assert cloned.tenant_id == tenant.id

      assert {:ok, updated} =
               Policies.update_policy(cloned, %{name: "Updated clone"}, actor: actor)

      assert {:ok, _} = Policies.delete_policy(updated, actor: actor)
    end)

    Repo.with_tenant(nil, fn ->
      assert Enum.any?(Policies.list_templates(), &(&1.id == template.id))

      assert Repo.query!("DELETE FROM accounting_policies WHERE id = $1::text::uuid", [
               template.id
             ]).num_rows == 0
    end)
  end

  test "template synchronization requires a privileged maintenance connection" do
    with_maintenance_role(fn -> Policies.sync_templates!() end)

    error = assert_raise Postgrex.Error, fn -> Policies.sync_templates!() end
    assert error.postgres.code == :insufficient_privilege

    assert :ok = with_maintenance_role(fn -> Policies.sync_templates!() end)
    assert Policies.list_templates() != []
  end
end
