# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.BankAccountBalanceObservationTest do
  use Backfill.DataCase, async: true

  alias Ash.Resource.Info
  alias Backfill.Domains.Banking
  alias Backfill.Provenance.BankTransactionMutationCompanion
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.TenantsFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()

    account =
      Banking.create_bank_account!(
        %{
          tenant_id: tenant.id,
          source_system: "balance_observation_test",
          source_id: Ecto.UUID.generate(),
          institution_name: "Fixture Bank",
          name: "Checking",
          account_type: "checking",
          currency: "USD",
          current_balance: "100.00",
          available_balance: "80.00",
          balance_as_of: ~U[2026-09-01 00:00:00Z]
        },
        tenant: tenant.id,
        authorize?: false
      )

    %{tenant: tenant, account: account}
  end

  test "a newer observation preserves the exact accounting dependency read", context do
    authority = BankTransactionMutationCompanion.bank_account_read(context.account)

    assert {:ok, updated} = observe(context, context.account)
    assert Decimal.equal?(updated.current_balance, "150.50")
    assert Decimal.equal?(updated.available_balance, "140.25")
    assert DateTime.compare(updated.balance_as_of, ~U[2026-09-02 00:00:00Z]) == :eq
    assert updated.updated_at == context.account.updated_at
    assert BankTransactionMutationCompanion.bank_account_read(updated) == authority
  end

  test "stale structs cannot overwrite newer balance observations", context do
    assert {:ok, updated} = observe(context, context.account)

    assert {:error, _} =
             observe(context, context.account, %{balance_as_of: ~U[2026-09-03 00:00:00Z]})

    assert_same_account(context, updated)
  end

  test "stale structs cannot restore authority after an account change", context do
    changed =
      Banking.update_bank_account!(context.account, %{status: :closed},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert changed.updated_at != context.account.updated_at
    assert {:error, _} = observe(context, context.account)
    assert_same_account(context, changed)
  end

  test "older observations and conflicting balances at the same instant are rejected", context do
    assert {:error, _} =
             observe(context, context.account, %{balance_as_of: ~U[2026-08-31 00:00:00Z]})

    assert {:error, _} =
             observe(context, context.account, %{balance_as_of: context.account.balance_as_of})

    assert_same_account(context, context.account)
  end

  test "a repeated observation is harmless and cannot carry identity or metadata edits",
       context do
    assert {:ok, updated} = observe(context, context.account)
    assert {:ok, repeated} = observe(context, updated)
    assert repeated == updated

    for attrs <- [
          %{status: :closed},
          %{metadata: %{"forged" => true}},
          %{gl_account_id: Ecto.UUID.generate()}
        ] do
      assert {:error, _} = observe(context, updated, attrs)
    end

    assert_same_account(context, updated)
  end

  test "a balance observation requires a timestamp", context do
    assert {:error, _} = observe(context, context.account, %{balance_as_of: nil})
    assert_same_account(context, context.account)
  end

  test "an account with no previous balance can receive its first observation", context do
    initial =
      Banking.update_bank_account!(context.account, %{balance_as_of: nil},
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, updated} = observe(context, initial)
    assert Decimal.equal?(updated.current_balance, "150.50")
    assert updated.updated_at == initial.updated_at
  end

  defp observe(context, account, attrs \\ %{}) do
    Banking.observe_bank_balance(
      account,
      Map.merge(
        %{
          current_balance: "150.50",
          available_balance: "140.25",
          balance_as_of: ~U[2026-09-02 00:00:00Z]
        },
        attrs
      ),
      tenant: context.tenant.id,
      authorize?: false
    )
  end

  defp assert_same_account(context, expected) do
    actual =
      Banking.get_bank_account!(context.account.id, tenant: context.tenant.id, authorize?: false)

    fields = BankAccount |> Info.attribute_names() |> Enum.to_list()
    assert Map.take(actual, fields) == Map.take(expected, fields)
  end
end
