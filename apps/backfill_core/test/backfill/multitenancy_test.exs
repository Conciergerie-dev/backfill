# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.MultitenancyTest do
  use Backfill.DataCase, async: false

  import Backfill.FinanceFixtures
  import Backfill.TenantsFixtures

  alias Backfill.Repo
  alias Backfill.Resources.Finance.Invoice
  alias Decimal
  alias Ecto.Adapters.SQL

  setup do
    {:ok, tenant: tenant_fixture()}
  end

  test "put_tenant stores tenant setting for the transaction", %{tenant: tenant} do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant.id)
      assert current_tenant() == tenant.id
    end)
  end

  test "clear_tenant resets tenant setting", %{tenant: tenant} do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant.id)
      Repo.clear_tenant()
      assert current_tenant() in [nil, ""]
    end)
  end

  test "put_tenant accepts nil to clear context", %{tenant: tenant} do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant.id)
      Repo.put_tenant(nil)
      assert current_tenant() in [nil, ""]
    end)
  end

  test "allows persistence when tenant is present", %{tenant: tenant} do
    doc =
      create_canonical_invoice!(
        %{
          tenant_id: tenant.id,
          connection_id:
            Ash.create!(
              Backfill.Resources.TenantConnection,
              %{
                connector: "stripe",
                connection_id: "test",
                label: "Stripe Test",
                enabled: true,
                config: %{}
              },
              tenant: tenant.id
            ).id,
          source_system: "stripe",
          source_id: "evt_#{System.unique_integer([:positive])}",
          document_type: "invoice",
          currency: "USD",
          total_amount: Decimal.new("125.00"),
          recorded_at: DateTime.utc_now()
        },
        tenant: tenant.id
      )

    assert doc.tenant_id == tenant.id
    assert Repo.with_tenant(tenant.id, fn -> Repo.get!(Invoice, doc.id).id end) == doc.id
  end

  defp current_tenant do
    %Postgrex.Result{rows: [[value]]} =
      SQL.query!(Repo, "SELECT current_setting('app.current_tenant', true)", [])

    value
  end
end
