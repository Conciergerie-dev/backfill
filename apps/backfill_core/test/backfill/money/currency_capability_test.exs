# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.CurrencyCapabilityTest do
  use Backfill.DataCase

  alias Backfill.Money.CurrencyCapability
  alias Backfill.Resources.CurrencyOperationalEvent
  alias Backfill.Tenants

  import Backfill.TenantsFixtures

  test "requires adjacent transitions and the FX account slots for each posting tier" do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)

    assert {:error, %{type: :non_adjacent_currency_capability_transition}} =
             CurrencyCapability.transition(tenant.id, :foreign_posting)

    assert {:ok, tenant} = CurrencyCapability.transition(tenant.id, :foreign_documents)
    assert tenant.currency_capability == :foreign_documents

    assert {:error,
            %{
              type: :currency_capability_transition_blocked,
              blockers: [%{code: :missing_fx_account_slots, slots: missing}]
            }} = CurrencyCapability.transition(tenant.id, :foreign_posting)

    assert Enum.sort(missing) == ["realized_fx_gain", "realized_fx_loss"]

    create_default_chart(tenant.id)

    assert {:ok, tenant} = CurrencyCapability.transition(tenant.id, :foreign_posting)
    assert tenant.currency_capability == :foreign_posting
    assert {:ok, tenant} = CurrencyCapability.transition(tenant.id, :multi_currency)
    assert tenant.currency_capability == :multi_currency

    assert {:ok, same_tenant} = CurrencyCapability.transition(tenant.id, :multi_currency)
    assert same_tenant.id == tenant.id

    assert [_first, _second, _third] =
             Ash.read!(CurrencyOperationalEvent, tenant: tenant.id, authorize?: false)
  end

  test "rollback disables new behavior without deleting retained foreign state" do
    tenant = tenant_fixture(%{with_default_chart: true})
    Repo.put_tenant(tenant.id)

    Enum.each([:foreign_documents, :foreign_posting, :multi_currency], fn capability ->
      assert {:ok, _tenant} = CurrencyCapability.transition(tenant.id, capability)
    end)

    assert {:ok, plan} = CurrencyCapability.plan(tenant.id, :foreign_posting)
    assert plan.direction == :rollback
    assert plan.blockers == []

    assert {:ok, tenant} = CurrencyCapability.transition(tenant.id, :foreign_posting)
    assert tenant.currency_capability == :foreign_posting
    assert Tenants.get_tenant!(tenant.id).currency_capability == :foreign_posting
  end

  test "rejects unknown capability names" do
    tenant = tenant_fixture()

    assert {:error, %{type: :invalid_currency_capability, value: "global"}} =
             CurrencyCapability.transition(tenant.id, "global")
  end
end
