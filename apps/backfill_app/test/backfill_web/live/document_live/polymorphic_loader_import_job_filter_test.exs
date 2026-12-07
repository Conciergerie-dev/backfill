# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Live.DocumentLive.PolymorphicLoaderImportJobFilterTest do
  use BackfillWeb.ConnCase

  alias Backfill.Resources.Finance.Invoice
  alias BackfillWeb.Live.DocumentLive.PolymorphicLoader

  import Backfill.TenantsFixtures

  test "filters documents by import_job_id metadata", %{conn: _conn} do
    tenant = tenant_fixture()

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "csv_upload",
          connection_id: "test",
          label: "CSV Upload",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    import_job_id = Ash.UUID.generate()

    invoice_1 =
      create_invoice(tenant, connection.id, %{
        "metadata" => %{"import_job_id" => import_job_id}
      })

    _invoice_2 =
      create_invoice(tenant, connection.id, %{
        "metadata" => %{"import_job_id" => Ash.UUID.generate()}
      })

    docs =
      PolymorphicLoader.load_documents(tenant, "invoice",
        import_job_id: import_job_id,
        limit: 100
      )

    ids = Enum.map(docs, & &1.id)

    assert invoice_1.id in ids
    assert length(ids) == 1
  end

  defp create_invoice(tenant, connection_id, attrs) do
    Invoice
    |> Ash.Changeset.for_create(:ingest_invoice, %{
      tenant_id: tenant.id,
      canonical:
        %{
          "connection_id" => connection_id,
          "source_id" => Ash.UUID.generate(),
          "source_system" => "csv_upload",
          "currency" => "USD",
          "total_amount" => Decimal.new("100.00"),
          "status" => "open",
          "issued_at" => DateTime.utc_now()
        }
        |> Map.merge(attrs)
    })
    |> Ash.create!(tenant: tenant.id)
  end
end
