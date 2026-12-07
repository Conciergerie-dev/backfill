# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.PurchaseOrders.ControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  alias Backfill.Resources.Finance.PurchaseOrder
  alias Backfill.Resources.Finance.Vendor

  describe "GET /v1/purchase_orders" do
    test "returns empty list when no purchase orders", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/purchase_orders")

      assert %{
               "object" => "list",
               "data" => [],
               "pagination" => %{"page" => 1, "limit" => 50}
             } = json_response(conn, 200)
    end

    test "returns purchase order list", %{conn: conn} do
      client = api_client_fixture()
      vendor = vendor_fixture(client.tenant)

      _purchase_order =
        purchase_order_fixture(client.tenant, %{
          vendor_id: vendor.id,
          vendor_name: vendor.name,
          document_number: "PO-1001",
          total_amount: Decimal.new("210.00"),
          issued_at: ~U[2026-04-10 00:00:00Z],
          expected_date: ~D[2026-04-20]
        })

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/purchase_orders")

      assert %{
               "object" => "list",
               "data" => [purchase_order],
               "pagination" => _
             } = json_response(conn, 200)

      assert purchase_order["object"] == "purchase_order"
      assert purchase_order["data"]["document_number"] == "PO-1001"
      assert purchase_order["data"]["vendor_id"] == vendor.id
      assert purchase_order["data"]["vendor_name"] == vendor.name
      assert purchase_order["data"]["approval_status"] == "draft"
      assert purchase_order["data"]["currency"] == "USD"
      assert purchase_order["data"]["total_amount"] == "210.00"
      assert purchase_order["data"]["expected_date"] == "2026-04-20"
      assert purchase_order["data"]["metadata"] == %{}
    end

    test "filters by approval status", %{conn: conn} do
      client = api_client_fixture()

      _draft =
        purchase_order_fixture(client.tenant, %{status: "draft", document_number: "PO-DRAFT"})

      _approved =
        purchase_order_fixture(client.tenant, %{status: "approved", document_number: "PO-APP"})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/purchase_orders?approval_status=approved")

      assert %{"data" => purchase_orders} = json_response(conn, 200)
      assert length(purchase_orders) == 1
      assert hd(purchase_orders)["data"]["approval_status"] == "approved"
      assert hd(purchase_orders)["data"]["document_number"] == "PO-APP"
    end

    test "rejects invalid filters", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/purchase_orders?approval_status=missing")

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"approval_status" => _}
             } = json_response(conn, 422)
    end
  end

  describe "GET /v1/purchase_orders/:id" do
    test "returns a single purchase order", %{conn: conn} do
      client = api_client_fixture()
      vendor = vendor_fixture(client.tenant)

      purchase_order =
        purchase_order_fixture(client.tenant, %{
          vendor_id: vendor.id,
          vendor_name: vendor.name,
          document_number: "PO-SHOW-1",
          total_amount: Decimal.new("225.00"),
          issued_at: ~U[2026-04-11 00:00:00Z]
        })

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/purchase_orders/#{purchase_order.id}")

      response = json_response(conn, 200)
      assert response["object"] == "purchase_order"
      assert response["id"] == purchase_order.id
      assert response["data"]["document_number"] == "PO-SHOW-1"
      assert response["data"]["vendor_name"] == vendor.name
      assert response["data"]["approval_status"] == "draft"
      assert response["data"]["total_amount"] == "225.00"
    end

    test "returns 404 for another tenant's purchase order", %{conn: conn} do
      owner = api_client_fixture()
      other = api_client_fixture()
      purchase_order = purchase_order_fixture(owner.tenant, %{})

      conn =
        conn
        |> bearer_auth(other)
        |> get("/v1/purchase_orders/#{purchase_order.id}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/purchase_orders" do
    test "creates a purchase order and returns projected data", %{conn: conn} do
      client = api_client_fixture()
      vendor = vendor_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/purchase_orders", %{
          "document_number" => "PO-POST-1",
          "vendor_id" => vendor.id,
          "currency" => "USD",
          "total_amount" => "325.00",
          "issued_at" => "2026-04-12T00:00:00Z",
          "expected_date" => "2026-04-30",
          "description" => "API-created purchase order"
        })

      response = json_response(conn, 201)
      assert response["object"] == "purchase_order"
      assert response["data"]["document_number"] == "PO-POST-1"
      assert response["data"]["vendor_id"] == vendor.id
      assert response["data"]["approval_status"] == "draft"
      assert response["data"]["source_system"] == "api"
      assert response["data"]["description"] == "API-created purchase order"
      assert response["data"]["total_amount"] == "325.00"
      assert response["data"]["expected_date"] == "2026-04-30"
    end
  end

  describe "PUT /v1/purchase_orders/:id" do
    test "updates a purchase order", %{conn: conn} do
      client = api_client_fixture()
      purchase_order = purchase_order_fixture(client.tenant, %{document_number: "PO-OLD"})

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/purchase_orders/#{purchase_order.id}", %{
          "document_number" => "PO-UPDATED",
          "description" => "Updated purchase order"
        })

      response = json_response(conn, 200)
      assert response["object"] == "purchase_order"
      assert response["data"]["document_number"] == "PO-UPDATED"
      assert response["data"]["description"] == "Updated purchase order"
    end
  end

  describe "DELETE /v1/purchase_orders/:id" do
    test "deletes a purchase order", %{conn: conn} do
      client = api_client_fixture()
      purchase_order = purchase_order_fixture(client.tenant, %{})

      conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/purchase_orders/#{purchase_order.id}")

      assert %{"id" => id, "object" => "purchase_order", "deleted" => true} =
               json_response(conn, 200)

      assert id == purchase_order.id
    end
  end

  defp purchase_order_fixture(tenant, attrs) do
    {:ok, purchase_order} =
      Ash.create(
        PurchaseOrder,
        Map.merge(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "test-po-#{System.unique_integer([:positive])}",
            document_number: "PO-#{System.unique_integer([:positive])}",
            vendor_name: "Fixture Vendor",
            status: "draft",
            currency: "USD",
            total_amount: Decimal.new("100.00"),
            issued_at: ~U[2026-04-01 00:00:00Z],
            metadata: %{}
          },
          attrs
        ),
        action: :ingest,
        tenant: tenant.id,
        authorize?: false
      )

    purchase_order
  end

  defp vendor_fixture(tenant, attrs \\ %{}) do
    {:ok, vendor} =
      Ash.create(
        Vendor,
        Map.merge(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "test-vendor-#{System.unique_integer([:positive])}",
            name: "Test Vendor",
            currency: "USD"
          },
          attrs
        ),
        action: :ingest,
        tenant: tenant.id,
        authorize?: false
      )

    vendor
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
