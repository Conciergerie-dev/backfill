# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.DatasetControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.Platform

  describe "GET /v1/datasets" do
    test "returns empty list when no saved views", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/datasets")

      assert %{"object" => "list", "data" => []} = json_response(conn, 200)
    end

    test "returns datasets list", %{conn: conn} do
      client = api_client_fixture()
      _view = saved_view_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/datasets")

      assert %{"object" => "list", "data" => [dataset]} = json_response(conn, 200)
      assert dataset["object"] == "dataset"
      assert dataset["data"]["name"] == "Test Dataset"
      assert dataset["data"]["scope"] == "invoices"
    end

    test "filters by scope", %{conn: conn} do
      client = api_client_fixture()
      _inv_view = saved_view_fixture(client.tenant, %{scope: :invoices, name: "Invoices View"})

      _pay_view =
        saved_view_fixture(client.tenant, %{scope: :payments, name: "Payments View"})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/datasets?scope=invoices")

      assert %{"data" => datasets} = json_response(conn, 200)
      assert length(datasets) == 1
      assert hd(datasets)["data"]["scope"] == "invoices"
    end

    test "returns 401 without valid auth", %{conn: conn} do
      conn = get(conn, "/v1/datasets")
      assert json_response(conn, 401)
    end

    test "requires reports read scope", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/datasets")

      assert %{
               "status" => "error",
               "code" => "forbidden",
               "message" => "This endpoint requires the 'reports:read' scope"
             } = json_response(conn, 403)
    end
  end

  describe "GET /v1/datasets/:id" do
    test "returns dataset with metadata", %{conn: conn} do
      client = api_client_fixture()
      view = saved_view_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/datasets/#{view.id}")

      response = json_response(conn, 200)
      assert response["object"] == "dataset"
      assert response["id"] == view.id
      assert response["data"]["name"] == "Test Dataset"
      assert response["data"]["scope"] == "invoices"
      assert Map.has_key?(response["data"], "json_schema")
    end

    test "returns 404 for non-existent dataset", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/datasets/#{Ecto.UUID.generate()}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "GET /v1/datasets/:id/data" do
    test "rejects invalid pagination and format params", %{conn: conn} do
      client = api_client_fixture()
      id = Ecto.UUID.generate()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/datasets/#{id}/data?limit=abc")

      assert %{"status" => "error", "code" => "validation_error"} = json_response(conn, 422)

      conn =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/datasets/#{id}/data?offset=-1")

      assert %{"status" => "error", "code" => "validation_error"} = json_response(conn, 422)

      conn =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/datasets/#{id}/data?format=xml")

      assert %{"status" => "error", "code" => "validation_error"} = json_response(conn, 422)
    end
  end

  defp saved_view_fixture(tenant, attrs \\ %{}) do
    {:ok, view} =
      Platform.create_saved_view(
        Map.merge(
          %{
            tenant_id: tenant.id,
            name: "Test Dataset",
            scope: :invoices,
            filters: %{},
            sort: %{},
            columns: %{}
          },
          attrs
        ),
        tenant: tenant.id
      )

    view
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
