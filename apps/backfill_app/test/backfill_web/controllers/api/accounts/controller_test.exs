# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Accounts.ControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.Ledger

  describe "GET /v1/accounts" do
    test "returns accounts list", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/accounts")

      assert %{
               "object" => "list",
               "as_of_date" => _,
               "data" => accounts,
               "pagination" => %{"page" => 1, "limit" => 50}
             } = json_response(conn, 200)

      assert is_list(accounts)
    end

    test "accepts as_of_date parameter", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/accounts?as_of_date=2025-01-01")

      assert %{
               "object" => "list",
               "as_of_date" => "2025-01-01",
               "data" => _
             } = json_response(conn, 200)
    end

    test "returns 401 without valid signature", %{conn: conn} do
      conn = get(conn, "/v1/accounts")
      assert json_response(conn, 401)
    end

    test "filters by type parameter", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/accounts?type=asset")

      assert %{
               "object" => "list",
               "data" => accounts
             } = json_response(conn, 200)

      # All returned accounts should be of asset type (or empty if COA has no assets)
      Enum.each(accounts, fn acct ->
        assert acct["data"]["account_type"] == "asset"
      end)
    end

    test "rejects invalid query filters", %{conn: conn} do
      client = api_client_fixture()

      date_conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/accounts?as_of_date=not-a-date")

      assert %{"status" => "error", "code" => "validation_error"} =
               json_response(date_conn, 422)

      type_conn =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/accounts?type=bogus")

      assert %{"status" => "error", "code" => "validation_error"} =
               json_response(type_conn, 422)

      active_conn =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/accounts?active=maybe")

      assert %{"status" => "error", "code" => "validation_error"} =
               json_response(active_conn, 422)
    end
  end

  describe "GET /v1/accounts/:code_or_id" do
    test "returns 404 for non-existent code", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/accounts/9999")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end

    test "returns 404 for non-existent UUID", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/accounts/#{Ecto.UUID.generate()}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/accounts" do
    test "requires finance write scope", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/accounts", %{})

      assert %{
               "status" => "error",
               "code" => "forbidden",
               "message" => "This endpoint requires the 'finance:write' scope"
             } = json_response(conn, 403)
    end

    test "replays the stored response for duplicate idempotency keys", %{conn: conn} do
      client = api_client_fixture()
      unique = System.unique_integer([:positive])
      code = "1990-#{unique}"

      body =
        Jason.encode!(%{
          "account_id" => "api-idem-account-#{unique}",
          "name" => "Idempotent API Account #{unique}",
          "code" => code,
          "type" => "asset",
          "sub_type" => "bank"
        })

      key = "account-create-#{unique}"

      first =
        conn
        |> bearer_auth(client)
        |> put_req_header("idempotency-key", key)
        |> post("/v1/accounts", body)

      replay =
        build_conn()
        |> bearer_auth(client)
        |> put_req_header("idempotency-key", key)
        |> post("/v1/accounts", body)

      assert json_response(first, 201) == json_response(replay, 201)
      assert get_resp_header(first, "idempotency-replayed") == ["false"]
      assert get_resp_header(replay, "idempotency-replayed") == ["true"]

      list_conn =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/accounts?type=asset")

      assert %{"data" => accounts} = json_response(list_conn, 200)
      assert accounts |> Enum.filter(&(get_in(&1, ["data", "code"]) == code)) |> length() == 1
    end

    test "returns 409 when an idempotency key is reused with a different body", %{conn: conn} do
      client = api_client_fixture()
      unique = System.unique_integer([:positive])
      key = "account-conflict-#{unique}"

      first_body =
        Jason.encode!(%{
          "account_id" => "api-conflict-account-#{unique}",
          "name" => "Original API Account",
          "type" => "asset"
        })

      first =
        conn
        |> bearer_auth(client)
        |> put_req_header("idempotency-key", key)
        |> post("/v1/accounts", first_body)

      assert json_response(first, 201)["data"]["name"] == "Original API Account"

      conflict_body =
        Jason.encode!(%{
          "account_id" => "api-conflict-account-#{unique}",
          "name" => "Changed API Account",
          "type" => "asset"
        })

      conflict =
        build_conn()
        |> bearer_auth(client)
        |> put_req_header("idempotency-key", key)
        |> post("/v1/accounts", conflict_body)

      assert %{
               "status" => "error",
               "code" => "idempotency_key_conflict"
             } = json_response(conflict, 409)
    end
  end

  describe "PUT /v1/accounts/:id" do
    test "updates an account by UUID", %{conn: conn} do
      client = api_client_fixture()
      account = account_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/accounts/#{account.id}", %{
          "name" => "Updated API Account",
          "code" => "1999",
          "description" => "Updated from API",
          "active" => false
        })

      response = json_response(conn, 200)
      assert response["object"] == "account"
      assert response["id"] == account.id
      assert response["data"]["name"] == "Updated API Account"
      assert response["data"]["code"] == "1999"
      assert response["data"]["description"] == "Updated from API"
      assert response["data"]["is_active"] == false
    end

    test "requires finance write scope", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})
      account = account_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/accounts/#{account.id}", %{"name" => "Blocked Update"})

      assert %{
               "status" => "error",
               "code" => "forbidden",
               "message" => "This endpoint requires the 'finance:write' scope"
             } = json_response(conn, 403)
    end

    test "returns 404 for account code identifiers", %{conn: conn} do
      client = api_client_fixture()
      _account = account_fixture(client.tenant, %{code: "1000"})

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/accounts/1000", %{"name" => "Code Update"})

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/accounts/bulk" do
    test "requires finance write scope", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/accounts/bulk", %{accounts: []})

      assert %{
               "status" => "error",
               "code" => "forbidden",
               "message" => "This endpoint requires the 'finance:write' scope"
             } = json_response(conn, 403)
    end

    test "creates multiple chart of accounts entries", %{conn: conn} do
      client = api_client_fixture()

      body =
        Jason.encode!(%{
          accounts: [
            %{
              account_id: "api-bulk-cash-#{System.unique_integer([:positive])}",
              name: "API Bulk Cash",
              type: "asset",
              sub_type: "bank"
            },
            %{
              account_id: "api-bulk-revenue-#{System.unique_integer([:positive])}",
              name: "API Bulk Revenue",
              type: "revenue"
            }
          ]
        })

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/accounts/bulk", body)

      assert %{
               "object" => "bulk_result",
               "data" => %{
                 "processed" => 2,
                 "succeeded" => 2,
                 "failed" => 0,
                 "results" => results
               }
             } = json_response(conn, 200)

      assert [%{"status" => "success"}, %{"status" => "success"}] = results
    end

    test "returns per-item errors for invalid accounts", %{conn: conn} do
      client = api_client_fixture()

      body =
        Jason.encode!(%{
          accounts: [
            %{name: "Valid Bulk Expense", type: "expense"},
            %{name: "Missing Type"}
          ]
        })

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/accounts/bulk", body)

      assert %{
               "object" => "bulk_result",
               "data" => %{
                 "processed" => 2,
                 "succeeded" => 1,
                 "failed" => 1,
                 "results" => [_success, error]
               }
             } = json_response(conn, 200)

      assert error["status"] == "error"
      assert error["index"] == 1
    end

    test "rejects non-array accounts payload", %{conn: conn} do
      client = api_client_fixture()
      body = Jason.encode!(%{accounts: "not-an-array"})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/accounts/bulk", body)

      assert %{"status" => "error", "code" => "validation_error"} =
               json_response(conn, 422)
    end
  end

  defp account_fixture(tenant, attrs \\ %{}) do
    Ledger.create_canonical_account!(
      Map.merge(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "acct-#{System.unique_integer([:positive])}",
          name: "Test Account",
          code: "1000-#{System.unique_integer([:positive])}",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        attrs
      ),
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
