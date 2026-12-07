# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankAccounts.ControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  alias Backfill.Resources.Finance.BankAccount

  describe "GET /v1/bank/accounts" do
    test "returns empty list when no accounts", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank/accounts")

      assert %{
               "object" => "list",
               "data" => [],
               "pagination" => %{"page" => 1, "limit" => 50}
             } = json_response(conn, 200)
    end

    test "returns accounts list with pending count", %{conn: conn} do
      client = api_client_fixture()
      _account = bank_account_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank/accounts")

      assert %{
               "object" => "list",
               "data" => [account],
               "pagination" => _
             } = json_response(conn, 200)

      assert account["data"]["bank_account_id"] =~ "test-"
      assert account["data"]["name"] == "Test Bank Account"
      assert account["data"]["institution_name"] == "Test Bank"
      assert is_integer(account["data"]["pending_transactions"])
    end

    test "filters by active status", %{conn: conn} do
      client = api_client_fixture()
      _active = bank_account_fixture(client.tenant, %{status: :active, name: "Active"})
      _inactive = bank_account_fixture(client.tenant, %{status: :inactive, name: "Inactive"})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank/accounts?active=true")

      assert %{"data" => accounts} = json_response(conn, 200)
      assert length(accounts) == 1
      assert hd(accounts)["data"]["name"] == "Active"

      inactive_conn =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/bank/accounts?active=false")

      assert %{"data" => inactive_accounts} = json_response(inactive_conn, 200)
      assert length(inactive_accounts) == 1
      assert hd(inactive_accounts)["data"]["name"] == "Inactive"
    end

    test "rejects invalid filter params", %{conn: conn} do
      client = api_client_fixture()

      active_conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank/accounts?active=maybe")

      assert %{"status" => "error", "code" => "validation_error"} =
               json_response(active_conn, 422)

      status_conn =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/bank/accounts?status=missing")

      assert %{"status" => "error", "code" => "validation_error"} =
               json_response(status_conn, 422)
    end

    test "returns 401 without valid signature", %{conn: conn} do
      conn = get(conn, "/v1/bank/accounts")
      assert json_response(conn, 401)
    end
  end

  describe "GET /v1/bank/accounts/:id" do
    test "returns account with transaction counts", %{conn: conn} do
      client = api_client_fixture()
      account = bank_account_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank/accounts/#{account.id}")

      response = json_response(conn, 200)
      assert response["object"] == "bank_account"
      assert response["id"] == account.id
      assert response["data"]["name"] == "Test Bank Account"
      assert response["data"]["bank_account_id"] == account.source_id
      assert is_integer(response["data"]["pending_transactions"])
      assert is_integer(response["data"]["total_transactions"])
    end

    test "returns 404 for non-existent account", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank/accounts/#{Ecto.UUID.generate()}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/bank/accounts/:id/sync" do
    test "initiates sync for account", %{conn: conn} do
      client = api_client_fixture()
      account = bank_account_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/bank/accounts/#{account.id}/sync")

      response = json_response(conn, 200)
      assert response["object"] == "bank_account_sync"
      assert response["id"] == account.id
      assert response["data"]["status"] == "sync_initiated"
      assert response["data"]["message"] =~ "queued"
    end

    test "returns 404 for non-existent account", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/bank/accounts/#{Ecto.UUID.generate()}/sync")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  defp bank_account_fixture(tenant, attrs \\ %{}) do
    {:ok, account} =
      Ash.create(
        BankAccount,
        Map.merge(
          %{
            tenant_id: tenant.id,
            source_system: "test",
            source_id: "test-#{System.unique_integer([:positive])}",
            institution_name: "Test Bank",
            name: "Test Bank Account",
            account_type: "checking",
            currency: "USD",
            status: :active
          },
          attrs
        ),
        tenant: tenant.id
      )

    account
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
