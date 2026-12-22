# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.TransactionLinksTest do
  use Backfill.DataCase, async: false

  import Backfill.DocumentReviewFixtures

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Documents.TransactionLinks
  alias Backfill.Inbox.DocumentApproval.QontoMatch
  alias Backfill.Resources.Finance.{BankAccount, BankTransaction}
  alias Backfill.TenantsFixtures

  @date ~D[2026-12-01]

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{functional_currency: "EUR"})
    {user, _tenant, membership} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    {_task, upload} = document_task!(tenant, %{"document_type" => "receipt"})

    %{
      tenant: tenant,
      actor: Actor.new(user, tenant, membership),
      account: account!(tenant),
      upload: upload
    }
  end

  test "candidates are the exact outflows in the window, closest first", c do
    far = transaction!(c, "-35.00", ~U[2026-11-01 10:00:00Z])
    near = transaction!(c, "-35.00", ~U[2026-12-03 10:00:00Z])
    transaction!(c, "-35.01", ~U[2026-12-01 10:00:00Z])
    transaction!(c, "35.00", ~U[2026-12-01 10:00:00Z])
    transaction!(c, "-35.00", ~U[2026-09-01 10:00:00Z])

    assert ids(candidates(c, 35.0, "EUR", @date)) == [near.id, far.id]
    assert candidates(c, 35.0, "USD", @date) == []
    assert candidates(c, 35.0, "EUR", nil) == []
    assert candidates(c, nil, "EUR", @date) == []
  end

  test "link refuses another amount, another company, a viewer and a second link", c do
    txn = transaction!(c, "-35.00", ~U[2026-12-01 10:00:00Z])
    stranger = TenantsFixtures.tenant_fixture()

    foreign =
      transaction!(
        %{tenant: stranger, account: account!(stranger)},
        "-35.00",
        ~U[2026-12-01 10:00:00Z]
      )

    assert {:error, :not_reconcilable} = link(c, txn.id, 36.0, c.actor)
    assert {:error, :not_reconcilable} = link(c, foreign.id, 35.0, c.actor)
    assert {:error, :forbidden} = link(c, txn.id, 35.0, %{c.actor | role: :viewer})
    assert {:error, :forbidden} = link(c, txn.id, 35.0, nil)

    assert {:ok, linked} = link(c, txn.id, 35.0, c.actor)
    assert QontoMatch.bank_transaction_id(linked) == txn.id
    assert {:error, :already_linked} = link(c, txn.id, 35.0, c.actor)
  end

  test "states and documents read the link from both sides", c do
    txn = transaction!(c, "-35.00", ~U[2026-12-01 10:00:00Z])
    assert {:ok, upload} = link(c, txn.id, 35.0, c.actor)

    assert TransactionLinks.states(c.tenant.id, [{upload.id, 35.0, "EUR"}]) == %{
             upload.id => :matched
           }

    assert TransactionLinks.states(c.tenant.id, [{upload.id, 36.0, "EUR"}]) == %{
             upload.id => :mismatch
           }

    assert %{upload_id: id, task_status: :open} =
             TransactionLinks.documents_by_transaction(c.tenant.id, [txn.id])
             |> Map.fetch!(txn.id)
             |> hd()

    assert id == upload.id
  end

  defp candidates(c, total, currency, date),
    do: TransactionLinks.candidates(c.tenant.id, c.upload, total, currency, date)

  defp link(c, id, total, actor),
    do: TransactionLinks.link(c.tenant.id, c.upload, id, total, "EUR", actor)

  defp ids(rows), do: Enum.map(rows, & &1.id)

  defp account!(tenant) do
    Ash.create!(
      BankAccount,
      %{
        tenant_id: tenant.id,
        source_system: "qonto",
        source_id: "acc-#{System.unique_integer([:positive])}",
        institution_name: "Qonto",
        name: "Compte principal",
        account_type: "checking",
        currency: "EUR"
      },
      tenant: tenant.id
    )
  end

  defp transaction!(%{tenant: tenant, account: account}, amount, posted_at) do
    Ash.create!(
      BankTransaction,
      %{
        tenant_id: tenant.id,
        bank_account_id: account.id,
        source_system: "qonto",
        source_id: "tx-#{System.unique_integer([:positive])}",
        amount: Decimal.new(amount),
        currency: "EUR",
        posted_at: posted_at,
        transaction_type: "expense",
        status: :pending
      },
      tenant: tenant.id
    )
  end
end
