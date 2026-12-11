# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VatEstimate.ControllerTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.ApiClientsFixtures
  import Backfill.DocumentReviewFixtures

  alias Backfill.Actor
  alias Backfill.Documents.Approval
  alias Backfill.TenantsFixtures

  @path "/v1/reports/vat_estimate"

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

    %{tenant: tenant}
  end

  defp approve_bill!(tenant) do
    client = api_client_fixture(%{tenant: tenant, scopes: ["documents:write"]})

    {_task, upload} =
      document_task!(tenant, %{
        "document_type" => "invoice",
        "vendor_name" => "Le Bistrot",
        "customer_name" => "Conciergerie Dev",
        "invoice_number" => "F-1",
        "invoice_date" => "2026-11-10",
        "currency" => "EUR",
        "total_amount" => 32.5,
        "subtotal" => 28.18,
        "tax_amount" => 4.32,
        "tax_breakdown" => [
          %{"rate" => 10, "taxable_amount" => 18.18, "tax_amount" => 1.82},
          %{"rate" => 20, "taxable_amount" => 10.0, "tax_amount" => 2.5}
        ],
        "vat_mention" => "none"
      })

    actor =
      Actor.for_api_client(client.tenant,
        scopes: client.scopes,
        api_client_id: client.id,
        api_client_name: client.name
      )

    request = %{request_id: "req-1", session_digest: String.duplicate("a", 64)}
    {:ok, _result} = Approval.approve(tenant, upload, actor, request)
  end

  defp get_estimate(conn, tenant, scopes, query) do
    client = api_client_fixture(%{tenant: tenant, scopes: scopes})

    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> get(@path, query)
  end

  test "returns the estimate for the period", %{conn: conn, tenant: tenant} do
    approve_bill!(tenant)

    body =
      conn
      |> get_estimate(tenant, ["finance:read"], %{
        "start_date" => "2026-11-01",
        "end_date" => "2026-11-30"
      })
      |> json_response(200)

    assert body["object"] == "vat_estimate"
    assert body["basis"] == "document_date"
    assert body["currency"] == "EUR"
    assert Decimal.equal?(body["deductible"], "4.32")
    assert Decimal.equal?(body["estimate"], "-4.32")
    assert body["drafts"] == 1
  end

  test "an empty period is zeros", %{conn: conn, tenant: tenant} do
    body =
      conn
      |> get_estimate(tenant, ["finance:read"], %{
        "start_date" => "2026-11-01",
        "end_date" => "2026-11-30"
      })
      |> json_response(200)

    assert Decimal.equal?(body["estimate"], "0")
    assert body["documents"] == 0

    assert body["not_covered"] == %{
             "unknown_vat" => 0,
             "reverse_charge" => 0,
             "deduction_unset" => 0,
             "other_currency" => 0
           }
  end

  test "start_date after end_date is invalid_payload", %{conn: conn, tenant: tenant} do
    conn
    |> get_estimate(tenant, ["finance:read"], %{
      "start_date" => "2026-12-01",
      "end_date" => "2026-11-30"
    })
    |> json_response(422)
  end

  test "a missing date is invalid_payload", %{conn: conn, tenant: tenant} do
    conn
    |> get_estimate(tenant, ["finance:read"], %{"start_date" => "2026-11-01"})
    |> json_response(422)
  end

  test "an unreadable date is invalid_payload", %{conn: conn, tenant: tenant} do
    conn
    |> get_estimate(tenant, ["finance:read"], %{"start_date" => "x", "end_date" => "2026-11-30"})
    |> json_response(422)
  end

  test "a key with only reports:read is allowed", %{conn: conn, tenant: tenant} do
    conn
    |> get_estimate(tenant, ["reports:read"], %{
      "start_date" => "2026-11-01",
      "end_date" => "2026-11-30"
    })
    |> json_response(200)
  end

  test "a key with only documents:write is forbidden", %{conn: conn, tenant: tenant} do
    conn
    |> get_estimate(tenant, ["documents:write"], %{
      "start_date" => "2026-11-01",
      "end_date" => "2026-11-30"
    })
    |> json_response(403)
  end
end
