# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorCredits.ControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures

  alias Backfill.Actor
  alias Backfill.Inbound.Finance.{VendorCreditReactor, VendorCreditWorkflow}
  alias Backfill.Provenance.GlMutationRegistry
  alias Backfill.Provenance.Specs.VendorCredit, as: VendorCreditSpec
  alias Backfill.Resources.Finance.Vendor
  alias Backfill.Resources.Finance.VendorCredit
  alias Backfill.Test.TenantRecords

  @mutation_skip if GlMutationRegistry.registered_spec?(VendorCreditSpec),
                   do: false,
                   else: "VendorCredit provenance spec is unregistered"

  describe "GET /v1/vendor_credits" do
    test "returns empty list when no vendor credits", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_credits")

      assert %{
               "object" => "list",
               "data" => [],
               "pagination" => %{"page" => 1, "limit" => 50}
             } = json_response(conn, 200)
    end

    test "returns vendor credit list", %{conn: conn} do
      client = api_client_fixture()
      vendor = vendor_fixture(client.tenant)

      _vendor_credit =
        vendor_credit_fixture(client, %{
          vendor_id: vendor.id,
          vendor_name: vendor.name,
          document_number: "VC-1001",
          total_amount: Decimal.new("210.00"),
          credit_date: ~D[2026-04-10]
        })

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_credits")

      assert %{
               "object" => "list",
               "data" => [vendor_credit],
               "pagination" => _
             } = json_response(conn, 200)

      assert vendor_credit["object"] == "vendor_credit"
      assert vendor_credit["data"]["document_number"] == "VC-1001"
      assert vendor_credit["data"]["vendor_id"] == vendor.id
      assert vendor_credit["data"]["vendor_name"] == vendor.name
      assert vendor_credit["data"]["approval_status"] == "draft"
      assert vendor_credit["data"]["application_status"] == "open"
      assert vendor_credit["data"]["currency"] == "USD"

      assert Decimal.equal?(
               Decimal.new(vendor_credit["data"]["total_amount"]),
               Decimal.new("210.00")
             )

      assert Decimal.equal?(
               Decimal.new(vendor_credit["data"]["amount_remaining"]),
               Decimal.new("210.00")
             )

      assert vendor_credit["data"]["credit_date"] == "2026-04-10"
      assert vendor_credit["data"]["metadata"] == %{}
    end

    test "filters by status", %{conn: conn} do
      client = api_client_fixture()

      _draft =
        vendor_credit_fixture(client, %{status: "draft", document_number: "VC-DRAFT"})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_credits?status=draft")

      assert %{"data" => vendor_credits} = json_response(conn, 200)
      assert length(vendor_credits) == 1
      assert hd(vendor_credits)["data"]["approval_status"] == "draft"
      assert hd(vendor_credits)["data"]["document_number"] == "VC-DRAFT"
    end

    test "rejects invalid filters", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_credits?status=missing")

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"status" => _}
             } = json_response(conn, 422)
    end
  end

  describe "GET /v1/vendor_credits/:id" do
    test "returns a single vendor credit", %{conn: conn} do
      client = api_client_fixture()
      vendor = vendor_fixture(client.tenant)

      vendor_credit =
        vendor_credit_fixture(client, %{
          vendor_id: vendor.id,
          vendor_name: vendor.name,
          document_number: "VC-SHOW-1",
          total_amount: Decimal.new("225.00"),
          credit_date: ~D[2026-04-11]
        })

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_credits/#{vendor_credit.id}")

      response = json_response(conn, 200)
      assert response["object"] == "vendor_credit"
      assert response["id"] == vendor_credit.id
      assert response["data"]["document_number"] == "VC-SHOW-1"
      assert response["data"]["vendor_name"] == vendor.name
      assert response["data"]["approval_status"] == "draft"

      assert Decimal.equal?(
               Decimal.new(response["data"]["total_amount"]),
               Decimal.new("225.00")
             )
    end

    test "returns 404 for another tenant's vendor credit", %{conn: conn} do
      owner = api_client_fixture()
      other = api_client_fixture()
      vendor_credit = vendor_credit_fixture(owner, %{})

      conn =
        conn
        |> bearer_auth(other)
        |> get("/v1/vendor_credits/#{vendor_credit.id}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/vendor_credits" do
    @describetag skip: @mutation_skip

    test "creates a vendor credit and returns projected data", %{conn: conn} do
      client = api_client_fixture()
      vendor = vendor_fixture(client.tenant)

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/vendor_credits", %{
          "document_number" => "VC-POST-1",
          "vendor_id" => vendor.id,
          "currency" => "USD",
          "total_amount" => "325.00",
          "credit_date" => "2026-04-12",
          "description" => "API-created vendor credit"
        })

      response = json_response(conn, 201)
      assert response["object"] == "vendor_credit"
      assert response["data"]["document_number"] == "VC-POST-1"
      assert response["data"]["vendor_id"] == vendor.id
      assert response["data"]["approval_status"] == "draft"
      assert response["data"]["application_status"] == "open"
      assert response["data"]["source_system"] == "api"
      assert response["data"]["description"] == "API-created vendor credit"

      assert Decimal.equal?(
               Decimal.new(response["data"]["total_amount"]),
               Decimal.new("325.00")
             )

      assert response["data"]["credit_date"] == "2026-04-12"
    end
  end

  describe "PUT /v1/vendor_credits/:id" do
    @describetag skip: @mutation_skip

    test "updates a vendor credit", %{conn: conn} do
      client = api_client_fixture()
      vendor_credit = vendor_credit_fixture(client, %{document_number: "VC-OLD"})

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/vendor_credits/#{vendor_credit.id}", %{
          "document_number" => "VC-UPDATED",
          "description" => "Updated vendor credit"
        })

      response = json_response(conn, 200)
      assert response["object"] == "vendor_credit"
      assert response["data"]["document_number"] == "VC-UPDATED"
      assert response["data"]["description"] == "Updated vendor credit"
    end

    test "rejects lifecycle and application projection fields", %{conn: conn} do
      client = api_client_fixture()
      vendor_credit = vendor_credit_fixture(client, %{approval_status: "draft"})

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/vendor_credits/#{vendor_credit.id}", %{"amount_applied" => "10.00"})

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"status" => message}
             } = json_response(conn, 422)

      assert message =~ "dedicated authenticated workflows"
    end
  end

  describe "DELETE /v1/vendor_credits/:id" do
    @describetag skip: @mutation_skip

    test "deletes a vendor credit", %{conn: conn} do
      client = api_client_fixture()
      vendor_credit = vendor_credit_fixture(client, %{})

      conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/vendor_credits/#{vendor_credit.id}")

      assert %{
               "id" => id,
               "object" => "vendor_credit",
               "deleted" => true,
               "tombstoned" => true
             } =
               json_response(conn, 200)

      assert id == vendor_credit.id
    end
  end

  defp vendor_credit_fixture(client, attrs) do
    tenant = client.tenant

    payload =
      Map.merge(
        %{
          "credit_id" => "test-vc-#{System.unique_integer([:positive])}",
          "source_system" => "test",
          "document_number" => "VC-#{System.unique_integer([:positive])}",
          "vendor_name" => "Fixture Vendor",
          "status" => "draft",
          "approval_status" => "draft",
          "currency" => "USD",
          "total_amount" => "100.00",
          "credit_date" => "2026-04-01",
          "metadata" => %{},
          "lines" => []
        },
        Map.new(attrs, fn {key, value} ->
          value =
            case value do
              %Decimal{} = decimal -> Decimal.to_string(decimal)
              %Date{} = date -> Date.to_iso8601(date)
              other -> other
            end

          {to_string(key), value}
        end)
      )

    if GlMutationRegistry.registered_spec?(VendorCreditSpec) do
      actor =
        Actor.for_api_client(tenant,
          api_client_id: client.id,
          api_client_name: client.name,
          scopes: client.scopes
        )

      command_key = Ecto.UUID.generate()

      {:ok, result} =
        VendorCreditWorkflow.process(
          tenant,
          payload,
          actor: actor,
          actor_provenance: [
            surface: :api,
            action: :create,
            idempotency_key: command_key,
            correlation_id: command_key,
            executor_id: "VendorCreditControllerTest:create"
          ],
          quarantine?: false
        )

      TenantRecords.get!(tenant.id, VendorCredit, result.document_id)
    else
      {:ok, result} = Reactor.run(VendorCreditReactor, %{tenant: tenant, payload: payload})
      TenantRecords.get!(tenant.id, VendorCredit, result.document_id)
    end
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
