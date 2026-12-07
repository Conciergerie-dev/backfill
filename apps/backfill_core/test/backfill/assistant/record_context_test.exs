# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Assistant.RecordContextTest do
  use Backfill.DataCase, async: false

  alias Backfill.{AccountsFixtures, Actor, Assistant, TenantsFixtures}
  alias Backfill.Domains.Ledger

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    {user, tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    %{actor: Actor.new(user, tenant, membership)}
  end

  test "category suggestions cannot use a funding account as an expense", %{actor: actor} do
    {:ok, accounts} = Ledger.list_canonical_accounts(Assistant.opts(actor))
    expense = Enum.find(accounts, &(&1.type == "expense"))
    funding = Enum.find(accounts, &(&1.type in ["asset", "liability"]))

    assert {:ok, "expense_account_id"} =
             Assistant.category_account_field(actor, %{
               "transaction_type" => "expense",
               "account_id" => expense.id
             })

    assert {:error, _} =
             Assistant.category_account_field(actor, %{
               "transaction_type" => "expense",
               "account_id" => funding.id
             })

    assert {:error, _} =
             Assistant.category_account_field(actor, %{
               "transaction_type" => "deposit",
               "account_id" => expense.id
             })
  end

  test "all supported readers reject missing records instead of silently dropping context", %{
    actor: actor
  } do
    for type <- ~w(expense sales_receipt customer item vendor account journal_entry deposit
      bank_transfer vendor_bill bill_payment quote sales_order purchase_order credit_memo
      vendor_credit refund_receipt payout inbox_task) do
      assert {:error, _} =
               Assistant.selected_record(actor, %{"type" => type, "id" => Ash.UUID.generate()})

      assert {:ok, nil} = Assistant.selected_record(actor, %{"type" => type, "id" => ""})
    end
  end

  test "account context uses its UUID and retains its accounting type", %{actor: actor} do
    {:ok, [account | _]} = Ledger.list_canonical_accounts(Assistant.opts(actor))
    {:ok, account} = Ledger.update_canonical_account(account, %{code: nil}, Assistant.opts(actor))
    selection = %{"type" => "account", "id" => account.id}
    assert {:ok, record} = Assistant.selected_record(actor, selection)
    assert record.id == account.id
    assert record.name == account.name
    assert record.account_type == account.type
    assert record.type == "account"
    assert {:ok, _} = Jason.encode(record)
    refute Map.has_key?(record, :metadata)

    {user, tenant, membership, _} = AccountsFixtures.admin_fixture()
    assert {:error, _} = Assistant.selected_record(Actor.new(user, tenant, membership), selection)
  end

  test "unknown browser record types cannot select an arbitrary resource", %{actor: actor} do
    assert {:ok, nil} =
             Assistant.selected_record(actor, %{
               "type" => "tenant_secret",
               "id" => Ash.UUID.generate()
             })

    assert {:ok, nil} = Assistant.selected_record(actor, %{})
  end
end
