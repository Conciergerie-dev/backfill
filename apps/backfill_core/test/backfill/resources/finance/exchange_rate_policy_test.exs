# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.ExchangeRatePolicyTest do
  use Backfill.DataCase

  alias Ash.Resource.Info
  alias Backfill.AccountsFixtures
  alias Backfill.Domains.Finance
  alias Backfill.Resources.Finance.ExchangeRate

  test "rates are append-only and expose deactivation instead of destruction" do
    refute Info.action(ExchangeRate, :destroy)
    assert Info.action(ExchangeRate, :deactivate)
  end

  setup do
    {_admin_user, tenant, _admin_tenant_user, admin_actor} = AccountsFixtures.admin_fixture()
    {member_user, member_tenant_user} = AccountsFixtures.add_user_to_tenant(tenant, role: :member)

    {accountant_user, accountant_tenant_user} =
      AccountsFixtures.add_user_to_tenant(tenant, role: :accountant)

    Repo.put_tenant(tenant.id)

    {:ok,
     tenant: tenant,
     admin_actor: admin_actor,
     member_actor: %Backfill.Actor{
       user: member_user,
       tenant: tenant,
       tenant_user: member_tenant_user,
       role: :member
     },
     accountant_actor: %Backfill.Actor{
       user: accountant_user,
       tenant: tenant,
       tenant_user: accountant_tenant_user,
       role: :accountant
     }}
  end

  test "members and accountants can read rates but cannot mutate them", ctx do
    rate =
      Finance.create_exchange_rate!(attrs(ctx.tenant.id, "admin-rate"),
        tenant: ctx.tenant.id,
        actor: ctx.admin_actor
      )

    Enum.each([ctx.member_actor, ctx.accountant_actor], fn actor ->
      assert [visible] = Finance.list_exchange_rates!(tenant: ctx.tenant.id, actor: actor)
      assert visible.id == rate.id

      assert {:error, %Ash.Error.Forbidden{}} =
               Finance.create_exchange_rate(attrs(ctx.tenant.id, Ecto.UUID.generate()),
                 tenant: ctx.tenant.id,
                 actor: actor
               )

      assert {:error, %Ash.Error.Forbidden{}} =
               Finance.deactivate_exchange_rate(rate, %{}, tenant: ctx.tenant.id, actor: actor)
    end)
  end

  defp attrs(tenant_id, source_reference) do
    %{
      tenant_id: tenant_id,
      rate_date: ~D[2026-07-14],
      from_currency: "EUR",
      to_currency: "USD",
      rate: Decimal.new("1.10"),
      source: "manual",
      source_reference: source_reference,
      observed_at: DateTime.utc_now()
    }
  end
end
