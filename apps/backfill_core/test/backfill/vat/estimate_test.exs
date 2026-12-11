# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.EstimateTest do
  use Backfill.DataCase, async: false

  import Backfill.ApiClientsFixtures
  import Backfill.DocumentReviewFixtures

  alias Backfill.Actor
  alias Backfill.Documents.Approval
  alias Backfill.TenantsFixtures
  alias Backfill.Vat.Estimate

  setup do
    tenant =
      TenantsFixtures.tenant_fixture(%{with_default_chart: true, functional_currency: "EUR"})

    # tenants is row-level secured when tests run as the application role.
    tenant =
      Backfill.Repo.with_tenant(tenant.id, fn ->
        Backfill.Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
          %{"deduction" => "full"},
          Ecto.UUID.dump!(tenant.id)
        ])

        Backfill.Repo.get!(Backfill.Resources.Tenant, tenant.id)
      end)

    client = api_client_fixture(%{tenant: tenant, scopes: ["documents:write"]})
    %{tenant: tenant, client: client}
  end

  defp bill!(context, date, number) do
    {_task, upload} =
      document_task!(context.tenant, %{
        "document_type" => "invoice",
        "vendor_name" => "Vendor #{number}",
        "customer_name" => "Conciergerie Dev",
        "invoice_number" => "F-#{number}",
        "invoice_date" => date,
        "currency" => "EUR",
        "total_amount" => 24.0,
        "subtotal" => 20.0,
        "tax_amount" => 4.0,
        "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 20.0, "tax_amount" => 4.0}],
        "vat_mention" => "none"
      })

    client = context.client

    actor =
      Actor.for_api_client(client.tenant,
        scopes: client.scopes,
        api_client_id: client.id,
        api_client_name: client.name
      )

    request = %{request_id: "req-#{number}", session_digest: String.duplicate("a", 64)}
    {:ok, %{record_id: id}} = Approval.approve(context.tenant, upload, actor, request)
    id
  end

  defp estimate(context),
    do: Estimate.compute(context.tenant, ~D[2026-11-01], ~D[2026-11-30])

  test "sums the period by document date", context do
    bill!(context, "2026-11-10", 1)
    bill!(context, "2026-10-31", 2)

    assert {:ok, report} = estimate(context)
    assert Decimal.equal?(report.deductible, "4.00")
    assert report.documents == 1
    assert report.drafts == 1
    assert report.basis == "document_date"
    assert report.start_date == ~D[2026-11-01]
  end

  test "excludes a voided vendor bill", context do
    id = bill!(context, "2026-11-10", 3)
    # The void action needs a GL tombstone context; the filter only reads approval_status.
    Backfill.Repo.query!(
      "UPDATE finance_vendor_bills SET approval_status = 'void' WHERE id = $1",
      [
        Ecto.UUID.dump!(id)
      ]
    )

    assert {:ok, report} = estimate(context)
    assert report.documents == 0
    assert Decimal.equal?(report.deductible, "0")
  end

  test "excludes a tombstoned document", context do
    id = bill!(context, "2026-11-10", 4)

    Backfill.Repo.query!(
      "UPDATE canonical_versions SET version_type = 'tombstone' WHERE document_id = $1 AND latest",
      [Ecto.UUID.dump!(id)]
    )

    assert {:ok, report} = estimate(context)
    assert report.documents == 0
  end
end
