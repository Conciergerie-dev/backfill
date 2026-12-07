# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.PoliciesFixtures do
  @moduledoc """
  Fixtures for accounting policy tests.
  """

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Platform
  alias Backfill.Policies
  alias Backfill.Policies.Templates
  alias Backfill.TenantContext

  @demo_tenants [
    %{id: "11111111-1111-1111-1111-111111111111", name: "Acme Corp", slug: "acme"},
    %{id: "22222222-2222-2222-2222-222222222222", name: "Globex LLC", slug: "globex"}
  ]

  def ensure_shared_templates(_context) do
    wanted_keys = MapSet.new(Templates.list_templates(), & &1.template_key)
    installed_keys = MapSet.new(Policies.list_templates(), & &1.template_key)

    unless MapSet.subset?(wanted_keys, installed_keys), do: Policies.sync_templates!()
    :ok
  end

  def ensure_demo_tenants! do
    Enum.map(@demo_tenants, fn %{id: id, name: name, slug: slug} ->
      TenantContext.with(id, fn ->
        Platform.create_tenant!(
          %{id: id, name: name, slug: slug},
          tenant: id,
          upsert?: true,
          upsert_identity: :tenant_slug
        )
      end)
    end)
  end

  def custom_policy_fixture(attrs \\ %{}) do
    [default_tenant | _] = @demo_tenants
    tenant_id = Map.get(attrs, :tenant_id) || Map.get(attrs, "tenant_id") || default_tenant.id

    {:ok, policy} =
      Policies.create_policy(
        Map.merge(
          %{
            tenant_id: tenant_id,
            name: "Custom Policy #{System.unique_integer()}",
            description: "Test policy",
            policy_type: "custom",
            category: "custom",
            status: "draft",
            policy_config: %{}
          },
          attrs
        ),
        actor: policy_actor(tenant_id)
      )

    policy
  end

  def policy_actor(tenant_id) do
    tenant = Platform.get_tenant!(tenant_id, tenant: tenant_id, authorize?: false)

    {user, tenant, membership} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant, role: :admin})

    Actor.new(user, tenant, membership)
  end
end
