# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Quotes.ControllerTest do
  use BackfillWeb.ConnCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.Finance
  alias Backfill.Resources.Finance.Quote
  alias Backfill.Workers.AuditLogWorker

  describe "GET /v1/quotes" do
    test "returns empty list when no quotes", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/quotes")

      assert %{
               "object" => "list",
               "data" => [],
               "pagination" => %{"page" => 1, "limit" => 50}
             } = json_response(conn, 200)
    end

    test "returns quote list", %{conn: conn} do
      client = api_client_fixture()
      customer = customer_fixture(client.tenant)

      _quote =
        quote_fixture(client.tenant, %{
          customer_id: customer.id,
          customer_name: customer.name,
          document_number: "Q-1001",
          total_amount: Decimal.new("150.00"),
          issued_at: ~U[2026-04-10 00:00:00Z],
          expires_at: ~U[2026-04-20 00:00:00Z]
        })

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/quotes")

      assert %{
               "object" => "list",
               "data" => [quote],
               "pagination" => _
             } = json_response(conn, 200)

      assert quote["object"] == "quote"
      assert quote["data"]["document_number"] == "Q-1001"
      assert quote["data"]["customer_id"] == customer.id
      assert quote["data"]["customer_name"] == customer.name
      assert quote["data"]["status"] == "draft"
      assert quote["data"]["approval_status"] == "draft"
      assert quote["data"]["currency"] == "USD"
      assert quote["data"]["total_amount"] == "150.00"
      assert quote["data"]["source_system"] == "test"
      assert quote["data"]["metadata"] == %{}
    end

    test "filters by status", %{conn: conn} do
      client = api_client_fixture()
      _draft = quote_fixture(client.tenant, %{status: "draft", document_number: "Q-DRAFT"})
      _accepted = quote_fixture(client.tenant, %{status: "accepted", document_number: "Q-ACC"})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/quotes?status=accepted")

      assert %{"data" => quotes} = json_response(conn, 200)
      assert length(quotes) == 1
      assert hd(quotes)["data"]["status"] == "accepted"
      assert hd(quotes)["data"]["document_number"] == "Q-ACC"
    end

    test "rejects invalid filters", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/quotes?status=missing")

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"status" => _}
             } = json_response(conn, 422)
    end

    test "returns 401 without valid auth", %{conn: conn} do
      conn = get(conn, "/v1/quotes")
      assert json_response(conn, 401)
    end
  end

  describe "GET /v1/quotes/:id" do
    test "returns a single quote", %{conn: conn} do
      client = api_client_fixture()
      customer = customer_fixture(client.tenant)

      quote =
        quote_fixture(client.tenant, %{
          customer_id: customer.id,
          customer_name: customer.name,
          document_number: "Q-SHOW-1",
          total_amount: Decimal.new("225.00"),
          issued_at: ~U[2026-04-11 00:00:00Z]
        })

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/quotes/#{quote.id}")

      response = json_response(conn, 200)
      assert response["object"] == "quote"
      assert response["id"] == quote.id
      assert response["data"]["document_number"] == "Q-SHOW-1"
      assert response["data"]["customer_name"] == customer.name
      assert response["data"]["status"] == "draft"
      assert response["data"]["total_amount"] == "225.00"
    end

    test "returns 404 for non-existent quote", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/quotes/#{Ecto.UUID.generate()}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/quotes" do
    test "creates a quote and returns projected data", %{conn: conn} do
      client = api_client_fixture()
      customer = customer_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/quotes", %{
          "document_number" => "Q-POST-1",
          "customer_id" => customer.id,
          "currency" => "USD",
          "total_amount" => "325.00",
          "issued_at" => "2026-04-12T00:00:00Z",
          "expires_at" => "2026-04-30T00:00:00Z",
          "description" => "API-created quote"
        })

      response = json_response(conn, 201)
      assert response["object"] == "quote"
      assert response["data"]["document_number"] == "Q-POST-1"
      assert response["data"]["customer_id"] == customer.id
      assert response["data"]["status"] == "draft"
      assert response["data"]["approval_status"] == "draft"
      assert response["data"]["source_system"] == "api"
      assert response["data"]["description"] == "API-created quote"
      assert response["data"]["total_amount"] == "325.00"

      assert_enqueued(
        worker: AuditLogWorker,
        args: %{
          resource_id: response["id"],
          actor_type: "api_client",
          actor_id: client.id
        }
      )
    end

    test "rejects an API client with only finance read permission", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/quotes", %{"currency" => "USD", "total_amount" => "100.00"})

      assert json_response(conn, 403)

      assert Backfill.Repo.with_tenant(client.tenant_id, fn ->
               Backfill.Repo.aggregate(Quote, :count)
             end) == 0
    end
  end

  describe "PUT /v1/quotes/:id" do
    test "updates a quote", %{conn: conn} do
      client = api_client_fixture()
      quote = quote_fixture(client.tenant, %{document_number: "Q-OLD"})

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/quotes/#{quote.id}", %{
          "document_number" => "Q-UPDATED",
          "description" => "Updated quote"
        })

      response = json_response(conn, 200)
      assert response["object"] == "quote"
      assert response["data"]["document_number"] == "Q-UPDATED"
      assert response["data"]["description"] == "Updated quote"
    end
  end

  describe "DELETE /v1/quotes/:id" do
    test "deletes a quote", %{conn: conn} do
      client = api_client_fixture()
      quote = quote_fixture(client.tenant, %{})

      conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/quotes/#{quote.id}")

      assert %{"id" => id, "object" => "quote", "deleted" => true} = json_response(conn, 200)
      assert id == quote.id
    end
  end

  defp quote_fixture(tenant, attrs) do
    {:ok, quote} =
      Ash.create(
        Quote,
        Map.merge(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "test-quote-#{System.unique_integer([:positive])}",
            document_number: "Q-#{System.unique_integer([:positive])}",
            customer_name: "Fixture Customer",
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

    quote
  end

  defp customer_fixture(tenant, attrs \\ %{}) do
    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: tenant.id,
          canonical:
            Map.merge(
              %{
                "source_id" => "test-cust-#{System.unique_integer([:positive])}",
                "source_system" => "test",
                "name" => "Test Customer",
                "currency" => "USD"
              },
              attrs
            )
        },
        tenant: tenant.id,
        authorize?: false
      )

    customer
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
