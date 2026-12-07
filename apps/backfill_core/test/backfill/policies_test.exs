# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.PoliciesTest do
  use Backfill.DataCase

  alias Backfill.Actor
  alias Backfill.Policies
  alias Backfill.Policies.AccountingPolicy
  alias Backfill.UserManagement
  import Backfill.PoliciesFixtures

  describe "templates" do
    @tag maintenance_sandbox: :app
    test "sync_templates!/0 is idempotent" do
      assert :ok = with_maintenance_role(&Policies.sync_templates!/0)
      installed = Enum.map(Policies.list_templates(), &{&1.template_key, &1.id})
      assert installed != []

      assert :ok = with_maintenance_role(&Policies.sync_templates!/0)
      assert Enum.map(Policies.list_templates(), &{&1.template_key, &1.id}) == installed
    end

    test "list_templates_by_category/1 filters templates" do
      ensure_shared_templates(%{})
      templates = Policies.list_templates_by_category("saas")
      assert templates != []
      assert Enum.all?(templates, &(&1.category == "saas"))
    end
  end

  describe "custom policies" do
    setup :ensure_shared_templates

    setup do
      [demo | _] = ensure_demo_tenants!()
      {:ok, tenant_id: demo.id}
    end

    test "requires a matching actor with policy administration permission", %{
      tenant_id: tenant_id
    } do
      attrs = %{tenant_id: tenant_id, name: "Authorized rule", policy_type: "custom"}
      other_actor = policy_actor("22222222-2222-2222-2222-222222222222")
      member_actor = Backfill.Actor.for_api_client(%{id: tenant_id}, scopes: ["finance:write"])

      assert {:error, :forbidden} = Policies.create_policy(attrs)
      assert {:error, :forbidden} = Policies.create_policy(attrs, actor: other_actor)
      assert {:error, :forbidden} = Policies.create_policy(attrs, actor: member_actor)

      assert {:error, :forbidden} =
               Policies.create_policy(Map.put(attrs, :tenant_id, nil),
                 actor: policy_actor(tenant_id)
               )

      policy = custom_policy_fixture(%{tenant_id: tenant_id})
      assert {:error, :forbidden} = Policies.update_policy(policy, %{name: "Changed"})
      assert {:error, :forbidden} = Policies.delete_policy(policy, actor: other_actor)

      assert {:error, :forbidden} =
               Policies.update_policy(policy, %{name: "Changed"}, actor: member_actor)
    end

    test "custom policy mutations cannot create templates or change tenant ownership", %{
      tenant_id: tenant_id
    } do
      actor = policy_actor(tenant_id)
      policy = custom_policy_fixture(%{tenant_id: tenant_id})

      for attrs <- [
            %{tenant_id: Ecto.UUID.generate()},
            %{tenant_id: nil},
            %{policy_type: "template", is_template: true, template_key: "reserved"},
            %{template_key: "reserved"}
          ] do
        assert {:error, %Ecto.Changeset{}} = Policies.update_policy(policy, attrs, actor: actor)
      end

      assert {:error, %Ecto.Changeset{}} =
               Policies.create_policy(
                 %{
                   tenant_id: tenant_id,
                   name: "Shared template attempt",
                   policy_type: "template",
                   is_template: true,
                   template_key: "reserved"
                 },
                 actor: actor
               )
    end

    test "a demoted user's cached admin actor cannot mutate custom policies", %{
      tenant_id: tenant_id
    } do
      actor = policy_actor(tenant_id)
      _remaining_admin = policy_actor(tenant_id)
      attrs = %{tenant_id: tenant_id, name: "Protected rule", policy_type: "custom"}

      assert {:ok, policy} = Policies.create_policy(attrs, actor: actor)

      assert {:ok, _membership} =
               UserManagement.update_user_role(actor.tenant_user, :viewer, actor: Actor.system())

      assert {:error, :forbidden} = Policies.create_policy(attrs, actor: actor)

      assert {:error, :forbidden} =
               Policies.update_policy(policy, %{name: "Unauthorized change"}, actor: actor)

      assert {:error, :forbidden} = Policies.delete_policy(policy, actor: actor)

      assert {:error, :forbidden} =
               Policies.update_test_status(policy, "success", nil, actor: actor)

      template = hd(Policies.list_templates())

      assert {:error, :forbidden} =
               Policies.clone_template(template.id, tenant_id, "Unauthorized clone", actor: actor)

      assert [%{id: policy_id, name: "Protected rule"}] = Policies.list_custom_policies(tenant_id)
      assert policy_id == policy.id
    end

    test "shared templates reject every tenant mutation while cloning remains available", %{
      tenant_id: tenant_id
    } do
      template = hd(Policies.list_templates())
      actor = policy_actor(tenant_id)

      assert {:error, :forbidden} =
               Policies.update_policy(template, %{name: "Changed"}, actor: actor)

      assert {:error, :forbidden} = Policies.delete_policy(template, actor: actor)

      assert {:error, :forbidden} =
               Policies.update_test_status(template, "success", nil, actor: actor)

      assert {:error, :forbidden} = Policies.clone_template(template.id, tenant_id)

      assert {:ok, cloned} =
               Policies.clone_template(template.id, tenant_id, "Tenant clone", actor: actor)

      assert {:ok, updated} = Policies.update_policy(cloned, %{name: "My rule"}, actor: actor)
      assert {:ok, _} = Policies.delete_policy(updated, actor: actor)
      assert Policies.get_template(template.template_key).name == template.name
    end

    test "list_custom_policies/1 returns only tenant-specific policies", %{tenant_id: tenant_id} do
      policy = custom_policy_fixture(%{tenant_id: tenant_id, name: "Tenant Policy"})

      _other_policy =
        custom_policy_fixture(%{tenant_id: "22222222-2222-2222-2222-222222222222", name: "Other"})

      result = Policies.list_custom_policies(tenant_id)

      assert Enum.map(result, & &1.id) == [policy.id]
    end

    test "clone_template/3 creates a draft custom policy", %{tenant_id: tenant_id} do
      template = Policies.list_templates() |> List.first()

      assert {:ok, %AccountingPolicy{} = cloned} =
               Policies.clone_template(template.id, tenant_id, "Cloned Template",
                 actor: policy_actor(tenant_id)
               )

      assert cloned.tenant_id == tenant_id
      assert cloned.name == "Cloned Template"
      assert cloned.policy_type == "custom"
      refute cloned.is_template
    end
  end

  describe "captured posting rules" do
    test "uses insertion order for tied priorities instead of UUID order" do
      matching_config = %{
        "rule_type" => "category_match",
        "conditions" => %{"category" => "Software"}
      }

      older = %{
        id: "ffffffff-ffff-4fff-8fff-ffffffffffff",
        inserted_at: ~U[2026-07-18 10:00:00Z],
        policy_config: matching_config,
        policy_type: "custom",
        priority: 10,
        status: "active"
      }

      newer = %{
        id: "00000000-0000-4000-8000-000000000000",
        inserted_at: ~U[2026-07-18 11:00:00Z],
        policy_config: matching_config,
        policy_type: "custom",
        priority: 10,
        status: "active"
      }

      assert Policies.get_matching_rule_from_snapshot(
               [newer, older],
               "expense",
               %{"category" => "Software"}
             ).id == older.id
    end

    test "preserves the live query's substring document-type compatibility" do
      rule = %{
        id: Ecto.UUID.generate(),
        inserted_at: ~U[2026-07-18 10:00:00Z],
        policy_config: %{
          "applicable_document_types" => ["finance.expense"],
          "rule_type" => "category_match",
          "conditions" => %{"category" => "Software"}
        },
        policy_type: "custom",
        priority: 10,
        status: "active"
      }

      assert Policies.get_matching_rule_from_snapshot(
               [rule],
               "expense",
               %{"category" => "Software"}
             ) == rule

      assert is_nil(
               Policies.get_matching_rule_from_snapshot(
                 [rule],
                 "invoice",
                 %{"category" => "Software"}
               )
             )
    end
  end
end
