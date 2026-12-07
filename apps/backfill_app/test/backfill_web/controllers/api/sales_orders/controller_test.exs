# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.SalesOrders.ControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  alias Backfill.Resources.Finance.SalesOrder

  describe "GET /v1/sales_orders" do
    test "returns empty list when no sales orders", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/sales_orders")

      assert %{
               "object" => "list",
               "data" => [],
               "pagination" => %{"page" => 1, "limit" => 50}
             } = json_response(conn, 200)
    end

    test "returns sales orders list", %{conn: conn} do
      client = api_client_fixture()
      order = sales_order_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/sales_orders")

      assert %{
               "object" => "list",
               "data" => [result],
               "pagination" => _
             } = json_response(conn, 200)

      assert result["object"] == "sales_order"
      assert result["id"] == order.id
      assert result["data"]["currency"] == "USD"
      assert result["data"]["status"] == "draft"
      assert result["data"]["sales_order_id"] == order.source_id
    end

    test "rejects invalid filters", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/sales_orders?status=missing")

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"status" => _}
             } = json_response(conn, 422)
    end

    test "returns 401 without valid auth", %{conn: conn} do
      conn = get(conn, "/v1/sales_orders")
      assert json_response(conn, 401)
    end
  end

  describe "GET /v1/sales_orders/:id" do
    test "returns a single sales order", %{conn: conn} do
      client = api_client_fixture()
      order = sales_order_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/sales_orders/#{order.id}")

      response = json_response(conn, 200)
      assert response["object"] == "sales_order"
      assert response["id"] == order.id
      assert response["data"]["sales_order_id"] == order.source_id
      assert response["data"]["total_amount"] == "125.00"
    end

    test "returns 404 for non-existent sales order", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/sales_orders/#{Ecto.UUID.generate()}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/sales_orders" do
    test "creates a sales order", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/sales_orders", %{
          "sales_order_id" => "SO-API-1",
          "document_number" => "SO-API-1",
          "currency" => "USD",
          "total_amount" => "275.00",
          "issued_at" => "2026-04-24T10:00:00Z"
        })

      response = json_response(conn, 201)
      assert response["object"] == "sales_order"
      assert response["data"]["sales_order_id"] == "SO-API-1"
      assert response["data"]["document_number"] == "SO-API-1"
      assert response["data"]["status"] == "draft"
      assert response["data"]["total_amount"] == "275.00"
    end

    test "returns 422 for invalid payload", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/sales_orders", %{"currency" => "USD"})

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"total_amount" => [_ | _]}
             } = json_response(conn, 422)
    end
  end

  describe "PUT /v1/sales_orders/:id" do
    test "updates a sales order", %{conn: conn} do
      client = api_client_fixture()
      order = sales_order_fixture(client.tenant, %{document_number: "SO-OLD"})

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/sales_orders/#{order.id}", %{
          "document_number" => "SO-UPDATED",
          "total_amount" => "175.00"
        })

      response = json_response(conn, 200)
      assert response["object"] == "sales_order"
      assert response["data"]["document_number"] == "SO-UPDATED"
      assert response["data"]["total_amount"] == "175.00"
    end
  end

  describe "DELETE /v1/sales_orders/:id" do
    test "deletes a sales order", %{conn: conn} do
      client = api_client_fixture()
      order = sales_order_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/sales_orders/#{order.id}")

      assert %{"id" => id, "object" => "sales_order", "deleted" => true} =
               json_response(conn, 200)

      assert id == order.id
    end
  end

  defp sales_order_fixture(tenant, attrs \\ %{}) do
    {:ok, order} =
      Ash.create(
        SalesOrder,
        Map.merge(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "test-so-#{System.unique_integer([:positive])}",
            currency: "USD",
            total_amount: Decimal.new("125.00"),
            status: :draft,
            issued_at: ~U[2026-04-24 10:00:00Z]
          },
          attrs
        ),
        action: :ingest,
        tenant: tenant.id,
        authorize?: false
      )

    order
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
