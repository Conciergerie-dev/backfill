# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.RecurringTemplates.ControllerTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.Finance

  describe "GET /v1/recurring_templates" do
    test "returns recurring templates", %{conn: conn} do
      client = api_client_fixture()

      {:ok, _template} =
        Finance.create_recurring_template(
          %{
            name: "Monthly rent",
            entity_type: :vendor_bill,
            mode: :scheduled,
            schedule: "0 9 1 * *",
            payload: %{
              "vendor_name" => "Landlord",
              "currency" => "USD",
              "total_amount" => "6000.00"
            }
          },
          tenant: client.tenant.id,
          authorize?: false
        )

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/recurring_templates")

      assert %{"object" => "list", "data" => [record], "pagination" => _} =
               json_response(conn, 200)

      assert record["object"] == "recurring_template"
      assert record["data"]["name"] == "Monthly rent"
      assert record["data"]["entity_type"] == "vendor_bill"
      assert record["data"]["schedule_label"] == "Monthly on day 1 at 09:00 UTC"
      assert record["data"]["payload"]["vendor_name"] == "Landlord"
    end
  end

  describe "POST /v1/recurring_templates" do
    test "creates a recurring template from structured schedule params", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/recurring_templates", %{
          "name" => "Monthly retainer",
          "entity_type" => "invoice",
          "mode" => "reminder",
          "frequency" => "monthly",
          "day_of_month" => 1,
          "time_of_day" => "09:00",
          "document_payload" => %{
            "customer_name" => "Acme",
            "currency" => "USD",
            "total_amount" => "500.00",
            "lines" => [%{"description" => "Retainer", "amount" => "500.00"}]
          }
        })

      assert %{"object" => "recurring_template", "data" => data} = json_response(conn, 201)
      assert data["name"] == "Monthly retainer"
      assert data["mode"] == "reminder"
      assert data["schedule"] == "0 9 1 * *"

      {:ok, [template]} =
        Finance.list_recurring_templates(tenant: client.tenant.id, authorize?: false)

      assert template.payload["customer_name"] == "Acme"
    end

    test "rejects non-object payloads", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/recurring_templates", %{
          "name" => "Bad payload",
          "entity_type" => "invoice",
          "document_payload" => "not-json"
        })

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"recurring_template" => "document_payload must be an object"}
             } = json_response(conn, 422)
    end
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
