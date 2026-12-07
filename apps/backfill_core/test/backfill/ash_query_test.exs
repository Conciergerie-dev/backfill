# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.AshQueryTest do
  use Backfill.DataCase

  alias Ash
  import Backfill.FinanceFixtures

  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias Backfill.Resources.{Finance.Invoice, TenantConnection}
  alias Decimal

  setup do
    tenant_id = Ecto.UUID.generate()
    Repo.put_tenant(tenant_id)

    tenant = Platform.create_tenant!(%{id: tenant_id, name: "Ash Tenant", slug: "ash-tenant"})

    connection =
      Ash.create!(
        TenantConnection,
        %{
          connector: "ash",
          connection_id: "ash",
          label: "Ash Connection",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    doc =
      create_canonical_invoice!(
        %{
          tenant_id: tenant.id,
          connection_id: connection.id,
          source_system: "ash",
          source_id: "ash-doc-1",
          document_type: "invoice",
          document_number: "ASH-DOC-1",
          currency: "USD",
          total_amount: Decimal.new("42.00"),
          recorded_at: DateTime.utc_now()
        },
        tenant: tenant.id
      )

    Repo.clear_tenant()

    {:ok, tenant: tenant, doc: doc}
  end

  test "Ash read honors tenant scoping", %{tenant: tenant, doc: doc} do
    assert [returned] = Ash.read!(Invoice, tenant: tenant.id)
    assert returned.id == doc.id

    assert [] = Ash.read!(Invoice, tenant: Ecto.UUID.generate())
  end
end
