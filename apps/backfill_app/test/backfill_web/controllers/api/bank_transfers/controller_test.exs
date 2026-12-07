# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.BankTransfers.ControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.{Banking, Ledger}
  alias Backfill.Inbound.Finance.BankTransferWorkflow
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion}
  alias Backfill.Resources.Finance.BankTransfer
  alias Backfill.Test.TenantRecords

  describe "GET /v1/bank_transfers" do
    test "returns empty list when no bank transfers", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank_transfers")

      assert %{
               "object" => "list",
               "data" => [],
               "pagination" => %{"page" => 1, "limit" => 50}
             } = json_response(conn, 200)
    end

    test "returns bank transfer list", %{conn: conn} do
      client = api_client_fixture()
      _transfer = bank_transfer_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank_transfers")

      assert %{
               "object" => "list",
               "data" => [transfer],
               "pagination" => _
             } = json_response(conn, 200)

      assert transfer["object"] == "bank_transfer"
      assert transfer["data"]["source_id"] =~ "test-bt-"
      assert transfer["data"]["currency"] == "USD"
      assert transfer["data"]["status"] == "draft"
      assert transfer["data"]["from_account_id"]
      assert transfer["data"]["to_account_id"]
    end

    test "filters by status", %{conn: conn} do
      client = api_client_fixture()
      _draft = bank_transfer_fixture(client.tenant, %{status: "draft"})
      _approved = bank_transfer_fixture(client.tenant, %{status: "approved"})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank_transfers?status=approved")

      assert %{"data" => transfers} = json_response(conn, 200)
      assert length(transfers) == 1
      assert hd(transfers)["data"]["status"] == "approved"
    end
  end

  describe "GET /v1/bank_transfers/:id" do
    test "returns a single bank transfer with account codes", %{conn: conn} do
      client = api_client_fixture()
      {from_account, to_account} = account_pair(client.tenant)

      assert {:ok, %{document_id: transfer_id}} =
               BankTransferWorkflow.process(client.tenant, %{
                 "transfer_id" => "bt-show-1",
                 "source_system" => "api",
                 "transfer_number" => "TR-SHOW-1",
                 "amount" => "250.00",
                 "currency" => "USD",
                 "transfer_date" => "2026-04-08",
                 "memo" => "Show transfer",
                 "from_account_id" => from_account.id,
                 "to_account_id" => to_account.id,
                 "status" => "approved"
               })

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/bank_transfers/#{transfer_id}")

      response = json_response(conn, 200)
      assert response["object"] == "bank_transfer"
      assert response["id"] == transfer_id
      assert response["data"]["source_id"] == "bt-show-1"
      assert response["data"]["transfer_number"] == "TR-SHOW-1"
      assert response["data"]["status"] == "approved"
      assert response["data"]["from_account_code"] == from_account.code
      assert response["data"]["to_account_code"] == to_account.code
    end

    test "returns 404 for another tenant's bank transfer", %{conn: conn} do
      owner = api_client_fixture()
      other = api_client_fixture()
      transfer = bank_transfer_fixture(owner.tenant)

      conn =
        conn
        |> bearer_auth(other)
        |> get("/v1/bank_transfers/#{transfer.id}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/bank_transfers" do
    test "creates a bank transfer through the workflow and returns projected data", %{conn: conn} do
      client = api_client_fixture()
      {from_account, to_account} = account_pair(client.tenant)
      key = "bank-transfer-create-#{System.unique_integer([:positive])}"

      payload = %{
        "transfer_number" => "TR-POST-1",
        "amount" => "325.00",
        "currency" => "USD",
        "transfer_date" => "2026-04-09",
        "memo" => "API-created transfer",
        "from_account_id" => from_account.id,
        "to_account_id" => to_account.id
      }

      conn =
        conn
        |> bearer_auth(client)
        |> put_req_header("idempotency-key", key)
        |> post("/v1/bank_transfers", payload)

      response = json_response(conn, 201)
      assert response["object"] == "bank_transfer"
      assert response["data"]["transfer_number"] == "TR-POST-1"
      assert response["data"]["source_system"] == "api"
      assert response["data"]["memo"] == "API-created transfer"
      assert response["data"]["status"] == "draft"
      assert response["data"]["from_account_id"] == from_account.id
      assert response["data"]["to_account_id"] == to_account.id
      assert Decimal.equal?(Decimal.new(response["data"]["amount"]), Decimal.new("325.00"))

      retry =
        build_conn()
        |> bearer_auth(client)
        |> put_req_header("idempotency-key", key)
        |> post("/v1/bank_transfers", payload)

      assert json_response(retry, 201) == response
      assert TenantRecords.count(client.tenant.id, BankTransfer) == 1
      assert TenantRecords.count(client.tenant.id, CanonicalVersion) == 1
      assert TenantRecords.count(client.tenant.id, CanonicalMutation) == 1
    end
  end

  describe "PUT /v1/bank_transfers/:id" do
    test "updates a bank transfer through the workflow", %{conn: conn} do
      client = api_client_fixture()
      transfer = bank_transfer_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/bank_transfers/#{transfer.id}", %{
          "transfer_number" => "TR-UPDATED",
          "memo" => "Updated transfer"
        })

      response = json_response(conn, 200)
      assert response["object"] == "bank_transfer"
      assert response["data"]["transfer_number"] == "TR-UPDATED"
      assert response["data"]["memo"] == "Updated transfer"
    end

    test "rejects unknown account references", %{conn: conn} do
      client = api_client_fixture()
      transfer = bank_transfer_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/bank_transfers/#{transfer.id}", %{
          "from_account_id" => Ecto.UUID.generate()
        })

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"from_account_id" => _}
             } = json_response(conn, 422)
    end
  end

  describe "DELETE /v1/bank_transfers/:id" do
    test "deletes a bank transfer through the workflow", %{conn: conn} do
      client = api_client_fixture()
      transfer = bank_transfer_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/bank_transfers/#{transfer.id}")

      assert %{"id" => id, "object" => "bank_transfer", "deleted" => true} =
               json_response(conn, 200)

      assert id == transfer.id
    end
  end

  defp bank_transfer_fixture(tenant, attrs \\ %{}) do
    {from_account, to_account} = account_pair(tenant)

    payload =
      Map.merge(
        %{
          "transfer_id" => "test-bt-#{System.unique_integer([:positive])}",
          "source_system" => "test",
          "transfer_number" => "TR-#{System.unique_integer([:positive])}",
          "amount" => "450.00",
          "currency" => "USD",
          "transfer_date" => "2026-04-07",
          "memo" => "Fixture transfer",
          "from_account_id" => from_account.id,
          "to_account_id" => to_account.id,
          "status" => "draft"
        },
        Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
      )

    {:ok, %{document_id: id}} = BankTransferWorkflow.process(tenant, payload)
    {:ok, transfer} = Banking.get_bank_transfer(id, tenant: tenant.id, authorize?: false)
    transfer
  end

  defp account_pair(tenant) do
    from_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "acct-from-#{System.unique_integer([:positive])}",
          name: "Checking",
          code: "1010-#{System.unique_integer([:positive])}",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    to_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "acct-to-#{System.unique_integer([:positive])}",
          name: "Savings",
          code: "1020-#{System.unique_integer([:positive])}",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    {from_account, to_account}
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
