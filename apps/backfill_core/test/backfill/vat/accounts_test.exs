# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.AccountsTest do
  use Backfill.DataCase, async: false

  import Ecto.Query

  alias Backfill.Domains.Ledger
  alias Backfill.Resources.Finance.Account
  alias Backfill.Test.TenantRecords
  alias Backfill.Vat.Accounts

  setup do
    {_user, tenant, _tenant_user, actor} = Backfill.AccountsFixtures.admin_fixture()
    %{tenant: tenant, actor: actor}
  end

  defp accounts_with_code(tenant, code),
    do: TenantRecords.all(tenant.id, from(a in Account, where: a.code == ^code))

  defp account!(tenant, attrs) do
    {:ok, account} =
      Ledger.create_canonical_account(
        Map.merge(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: "test-#{System.unique_integer([:positive])}",
            type: "asset",
            sub_type: "other_current_asset",
            active: true
          },
          attrs
        ),
        tenant: tenant.id,
        authorize?: false
      )

    account
  end

  defp latest_audit_job do
    Oban.Job
    |> where([j], j.worker == "Backfill.Workers.AuditLogWorker")
    |> order_by([j], desc: j.id)
    |> limit(1)
    |> Backfill.Repo.one()
  end

  test "creates 44566 and assigns tax_recoverable when nothing exists", context do
    assert {:ok, account} = Accounts.ensure(context.tenant.id, "tax_recoverable", context.actor)

    assert account.code == "44566"
    assert account.name == "TVA déductible sur autres biens et services"
    assert account.slot == "tax_recoverable"
    assert account.type == "asset"
    assert latest_audit_job().args["resource_id"] == account.id
  end

  test "reuses an existing 44566 with the exact name", context do
    existing =
      account!(context.tenant, %{
        code: "44566",
        name: "TVA déductible sur autres biens et services"
      })

    assert {:ok, account} = Accounts.ensure(context.tenant.id, "tax_recoverable", context.actor)
    assert account.id == existing.id
    assert account.slot == "tax_recoverable"
    assert length(accounts_with_code(context.tenant, "44566")) == 1
  end

  test "refuses a 44566 under another name", context do
    existing = account!(context.tenant, %{code: "44566", name: "TVA récupérable"})

    assert {:error, {:vat_account_conflict, "44566"}} =
             Accounts.ensure(context.tenant.id, "tax_recoverable", context.actor)

    assert [%{slot: nil, name: "TVA récupérable"}] = accounts_with_code(context.tenant, "44566")
    assert existing.slot == nil
  end

  test "keeps the account already assigned to the slot", context do
    assigned = account!(context.tenant, %{code: "4456", name: "TVA", slot: "tax_recoverable"})

    assert {:ok, account} = Accounts.ensure(context.tenant.id, "tax_recoverable", context.actor)
    assert account.id == assigned.id
    assert accounts_with_code(context.tenant, "44566") == []
  end

  test "creates 44571 for the tax slot", context do
    assert {:ok, account} = Accounts.ensure(context.tenant.id, "tax", context.actor)

    assert account.code == "44571"
    assert account.name == "TVA collectée"
    assert account.slot == "tax"
    assert account.type == "liability"
  end

  test "is idempotent", context do
    {:ok, first} = Accounts.ensure(context.tenant.id, "tax_recoverable", context.actor)
    {:ok, second} = Accounts.ensure(context.tenant.id, "tax_recoverable", context.actor)

    assert first.id == second.id
    assert length(accounts_with_code(context.tenant, "44566")) == 1
  end
end
