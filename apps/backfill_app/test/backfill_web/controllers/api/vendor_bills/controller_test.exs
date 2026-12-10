# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.VendorBills.ControllerTest do
  use BackfillWeb.ConnCase, async: true

  import Backfill.ApiClientsFixtures
  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.{VendorBillReactor, VendorBillWorkflow}
  alias Backfill.Provenance.GlMutationRegistry
  alias Backfill.Provenance.Specs.VendorBill, as: VendorBillSpec
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, TenantConnection}
  alias Backfill.Resources.Finance.VendorBill
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  @mutation_skip if GlMutationRegistry.registered_spec?(VendorBillSpec),
                   do: false,
                   else: "VendorBill provenance spec is unregistered"

  describe "GET /v1/vendor_bills" do
    test "returns empty list when no vendor bills", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_bills")

      assert %{
               "object" => "list",
               "data" => [],
               "pagination" => %{"page" => 1, "limit" => 50}
             } = json_response(conn, 200)
    end

    test "returns vendor bills list", %{conn: conn} do
      client = api_client_fixture()
      _bill = vendor_bill_fixture(client)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_bills")

      assert %{
               "object" => "list",
               "data" => [bill],
               "pagination" => _
             } = json_response(conn, 200)

      assert bill["object"] == "vendor_bill"
      assert bill["data"]["currency"] == "USD"
      assert bill["data"]["status"] == "draft"
      assert bill["data"]["vendor_id"] != nil
    end

    test "lists payment state and vendor name for each bill", %{conn: conn} do
      client = api_client_fixture()
      _bill = vendor_bill_fixture(client)

      conn = conn |> bearer_auth(client) |> get("/v1/vendor_bills")
      assert %{"data" => [bill]} = json_response(conn, 200)

      assert bill["data"]["payment_status"] == "unpaid"
      assert bill["data"]["amount_paid"] in ["0", "0.00"]
      assert bill["data"]["amount_remaining"] in ["500", "500.00"]
      assert bill["data"]["vendor_name"] == "Test Vendor"
    end

    test "filters bills by bill date with start_date and end_date", %{conn: conn} do
      client = api_client_fixture()
      _april = vendor_bill_fixture(client, %{"bill_date" => "2026-04-01"})
      may = vendor_bill_fixture(client, %{"bill_date" => "2026-05-10"})

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_bills?start_date=2026-05-01&end_date=2026-05-31")

      assert %{"data" => [bill]} = json_response(conn, 200)
      assert bill["id"] == may.id
    end

    test "lists the proof of each bill and filters by proof", %{conn: conn} do
      client = api_client_fixture()
      receipt = vendor_bill_fixture(client, %{"metadata" => %{"proof" => "receipt"}})
      invoice = vendor_bill_fixture(client, %{"metadata" => %{"proof" => "invoice"}})
      _unmarked = vendor_bill_fixture(client)

      assert %{"data" => bills} =
               conn |> bearer_auth(client) |> get("/v1/vendor_bills") |> json_response(200)

      assert bills |> Enum.map(& &1["data"]["proof"]) |> Enum.sort() == [
               nil,
               "invoice",
               "receipt"
             ]

      assert %{"data" => [only]} =
               build_conn()
               |> bearer_auth(client)
               |> get("/v1/vendor_bills?proof=receipt")
               |> json_response(200)

      assert only["id"] == receipt.id

      assert %{"data" => [only]} =
               build_conn()
               |> bearer_auth(client)
               |> get("/v1/vendor_bills?proof=invoice")
               |> json_response(200)

      assert only["id"] == invoice.id

      shown =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/vendor_bills/#{receipt.id}")
        |> json_response(200)

      assert shown["data"]["proof"] == "receipt"

      assert %{"code" => "validation_error", "details" => %{"proof" => _}} =
               build_conn()
               |> bearer_auth(client)
               |> get("/v1/vendor_bills?proof=photo")
               |> json_response(422)
    end

    test "exposes vat_mention, vat_to_check and vat_allocation from the bill metadata",
         %{conn: conn} do
      client = api_client_fixture()

      marked =
        vendor_bill_fixture(client, %{
          "metadata" => %{
            "vat_mention" => "reverse_charge",
            "vat_to_check" => false,
            "vat_allocation" => "shared"
          }
        })

      plain = vendor_bill_fixture(client)

      shown =
        conn |> bearer_auth(client) |> get("/v1/vendor_bills/#{marked.id}") |> json_response(200)

      assert shown["data"]["vat_mention"] == "reverse_charge"
      assert shown["data"]["vat_to_check"] == false
      assert shown["data"]["vat_allocation"] == "shared"

      bare =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/vendor_bills/#{plain.id}")
        |> json_response(200)

      assert bare["data"]["vat_mention"] == nil
      assert bare["data"]["vat_to_check"] == nil
      assert bare["data"]["vat_allocation"] == nil
    end

    test "rejects an unreadable start_date on bills", %{conn: conn} do
      client = api_client_fixture()

      conn = conn |> bearer_auth(client) |> get("/v1/vendor_bills?start_date=not-a-date")

      assert %{"code" => "validation_error", "details" => %{"start_date" => _}} =
               json_response(conn, 422)
    end

    test "filters by status", %{conn: conn} do
      client = api_client_fixture()

      _draft =
        vendor_bill_fixture(client, %{
          approval_status: "draft",
          document_number: "VB-DRAFT"
        })

      _paid =
        vendor_bill_fixture(client, %{
          approval_status: "approved",
          payment_status: "paid",
          document_number: "VB-PAID"
        })

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_bills?status=draft")

      assert %{"data" => bills} = json_response(conn, 200)
      assert length(bills) == 1
      assert hd(bills)["data"]["status"] == "draft"
    end

    test "respects pagination params", %{conn: conn} do
      client = api_client_fixture()

      for i <- 1..3 do
        vendor_bill_fixture(client, %{document_number: "VB-#{i}"})
      end

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_bills?limit=2&page=1")

      assert %{
               "data" => bills,
               "pagination" => %{"page" => 1, "limit" => 2}
             } = json_response(conn, 200)

      assert length(bills) == 2
    end

    test "rejects invalid filters", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_bills?status=missing")

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"status" => _}
             } = json_response(conn, 422)
    end

    test "returns 401 without valid auth", %{conn: conn} do
      conn = get(conn, "/v1/vendor_bills")
      assert json_response(conn, 401)
    end
  end

  describe "GET /v1/vendor_bills/:id" do
    test "returns a single vendor bill", %{conn: conn} do
      client = api_client_fixture()
      bill = vendor_bill_fixture(client)

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_bills/#{bill.id}")

      response = json_response(conn, 200)
      assert response["object"] == "vendor_bill"
      assert response["id"] == bill.id
      assert response["data"]["status"] == "draft"
      assert response["data"]["vendor_id"] == bill.vendor_id
    end

    test "returns 404 for non-existent vendor bill", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> get("/v1/vendor_bills/#{Ecto.UUID.generate()}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "DELETE /v1/vendor_bills/:id" do
    @describetag skip: @mutation_skip

    test "deletes a vendor bill", %{conn: conn} do
      client = api_client_fixture()
      bill = vendor_bill_fixture(client)

      conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/vendor_bills/#{bill.id}")

      response = json_response(conn, 200)
      assert response["deleted"] == true

      tombstone =
        Repo.with_tenant(client.tenant.id, fn ->
          Repo.get_by!(CanonicalVersion, document_id: bill.id, latest: true)
        end)

      assert tombstone.document_type == "finance.vendor_bill"
      assert tombstone.version_type == :tombstone
    end

    test "returns 404 for non-existent vendor bill", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> delete("/v1/vendor_bills/#{Ecto.UUID.generate()}")

      assert %{"status" => "error", "code" => "not_found"} = json_response(conn, 404)
    end
  end

  describe "POST /v1/vendor_bills" do
    @describetag skip: @mutation_skip

    test "creates a draft bill with stable line and UUID account authority", %{conn: conn} do
      client = api_client_fixture()
      vendor = api_vendor_fixture(client.tenant)

      account =
        Ledger.create_canonical_account!(
          %{
            tenant_id: client.tenant.id,
            source_system: "api",
            source_id: "vendor-bill-api-account-#{System.unique_integer([:positive])}",
            name: "Vendor Bill API Expense Without Code",
            type: "expense",
            sub_type: "operating_expense",
            active: true
          },
          tenant: client.tenant.id,
          authorize?: false
        )

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/vendor_bills", %{
          "vendor_id" => vendor.id,
          "document_number" => "VB-API-CREATE",
          "currency" => "USD",
          "total_amount" => "125.00",
          "bill_date" => "2026-07-30",
          "lines" => [
            %{
              "line_key" => "vendor-bill-api-line",
              "description" => "API supplies",
              "amount" => "125.00",
              "account_id" => account.id
            }
          ]
        })

      response = json_response(conn, 201)
      assert response["object"] == "vendor_bill"
      assert response["data"]["status"] == "draft"
      assert response["data"]["vendor_id"] == vendor.id
      assert response["data"]["total_amount"] == "125"
    end

    test "returns 422 for invalid payload", %{conn: conn} do
      client = api_client_fixture()

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/vendor_bills", %{
          "bill_id" => "bill-invalid",
          "currency" => "USD",
          "total_amount" => "10.00",
          "bill_date" => "2026-04-01"
        })

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"vendor_id" => [_ | _]}
             } = json_response(conn, 422)
    end
  end

  describe "PUT /v1/vendor_bills/:id" do
    @tag skip: @mutation_skip
    test "updates ordinary correction fields through the shared workflow", %{conn: conn} do
      client = api_client_fixture()
      bill = vendor_bill_fixture(client)

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/vendor_bills/#{bill.id}", %{
          "document_number" => "VB-API-UPDATED",
          "total_amount" => "525.00"
        })

      response = json_response(conn, 200)
      assert response["data"]["document_number"] == "VB-API-UPDATED"
      assert response["data"]["total_amount"] == "525"
      assert response["data"]["status"] == "draft"
    end

    test "rejects lifecycle and payment projection fields", %{conn: conn} do
      client = api_client_fixture()
      bill = vendor_bill_fixture(client, %{approval_status: "draft"})

      conn =
        conn
        |> bearer_auth(client)
        |> put("/v1/vendor_bills/#{bill.id}", %{"approval_status" => "approved"})

      assert %{
               "status" => "error",
               "code" => "validation_error",
               "details" => %{"status" => message}
             } = json_response(conn, 422)

      assert message =~ "dedicated authenticated workflows"
    end
  end

  describe "vendor bill lifecycle endpoints" do
    @describetag skip: @mutation_skip

    test "submits a draft vendor bill for approval", %{conn: conn} do
      client = api_client_fixture()
      bill = vendor_bill_fixture(client, %{approval_status: "draft"})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/vendor_bills/#{bill.id}/submit")

      response = json_response(conn, 200)
      assert response["object"] == "vendor_bill"
      assert response["data"]["status"] == "pending_approval"
    end

    test "rejects a pending vendor bill", %{conn: conn} do
      client = api_client_fixture()
      bill = vendor_bill_fixture(client, %{approval_status: "pending_approval"})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/vendor_bills/#{bill.id}/reject")

      response = json_response(conn, 200)
      assert response["data"]["status"] == "rejected"
    end

    test "approves a pending vendor bill", %{conn: conn} do
      tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
      client = api_client_fixture(%{tenant: tenant})
      bill = vendor_bill_fixture(client, %{approval_status: "pending_approval"})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/vendor_bills/#{bill.id}/approve")

      response = json_response(conn, 200)
      assert response["data"]["status"] == "approved"
    end

    test "voids a vendor bill", %{conn: conn} do
      client = api_client_fixture()
      bill = vendor_bill_fixture(client, %{approval_status: "draft"})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/vendor_bills/#{bill.id}/void")

      response = json_response(conn, 200)
      assert response["data"]["status"] == "void"
    end

    test "voids an approved unpaid bill through the authenticated endpoint", %{conn: conn} do
      client =
        api_client_fixture(%{tenant: TenantsFixtures.tenant_fixture(%{with_default_chart: true})})

      bill = approved_bill_fixture(client)

      response = conn |> bearer_auth(client) |> post("/v1/vendor_bills/#{bill.id}/void")
      assert json_response(response, 200)["data"]["status"] == "void"

      Repo.with_tenant(client.tenant.id, fn ->
        assert Repo.get!(VendorBill, bill.id).approval_status == :void

        assert %CanonicalVersion{version_type: :tombstone} =
                 Repo.get_by!(CanonicalVersion, document_id: bill.id, latest: true)
      end)
    end

    test "paid and partially paid bills return conflict without a tombstone", %{conn: conn} do
      client =
        api_client_fixture(%{tenant: TenantsFixtures.tenant_fixture(%{with_default_chart: true})})

      for {status, paid} <- [{:partially_paid, "25"}, {:paid, "500"}] do
        bill = approved_bill_fixture(client)

        versions_before =
          Repo.with_tenant(client.tenant.id, fn ->
            assert {1, _} =
                     Repo.update_all(from(b in VendorBill, where: b.id == ^bill.id),
                       set: [payment_status: status, amount_paid: Decimal.new(paid)]
                     )

            Repo.aggregate(CanonicalVersion, :count)
          end)

        response =
          conn |> recycle() |> bearer_auth(client) |> post("/v1/vendor_bills/#{bill.id}/void")

        assert json_response(response, 409)["code"] == "conflict"

        Repo.with_tenant(client.tenant.id, fn ->
          reloaded = Repo.get!(VendorBill, bill.id)
          assert reloaded.approval_status == :approved
          assert Decimal.eq?(reloaded.amount_paid, paid)
          assert Repo.aggregate(CanonicalVersion, :count) == versions_before
        end)
      end
    end

    test "returns 409 for an invalid lifecycle state", %{conn: conn} do
      client = api_client_fixture()
      bill = vendor_bill_fixture(client, %{approval_status: "approved"})

      conn =
        conn
        |> bearer_auth(client)
        |> post("/v1/vendor_bills/#{bill.id}/submit")

      assert %{
               "status" => "error",
               "code" => "conflict",
               "message" => message
             } = json_response(conn, 409)

      assert message ==
               "Vendor bill command conflicts with its accepted identity or current head"
    end
  end

  defp approved_bill_fixture(client) do
    bill = vendor_bill_fixture(client, %{approval_status: "pending_approval"})

    actor =
      Actor.for_api_client(client.tenant,
        api_client_id: client.id,
        api_client_name: client.name,
        scopes: client.scopes
      )

    lifecycle_fixture!(client.tenant, actor, bill, :approve)
  end

  defp vendor_bill_fixture(client, attrs \\ %{}) do
    tenant = client.tenant

    connection =
      Ash.create!(
        TenantConnection,
        %{
          connector: "test",
          connection_id: "vendor-bill-api-test-#{System.unique_integer([:positive])}",
          label: "Vendor Bill API Test",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id,
        authorize?: false
      )

    # Create a vendor first since vendor_id is required
    {:ok, vendor} =
      Ash.create(
        Backfill.Resources.Finance.Vendor,
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "test-vendor-#{System.unique_integer([:positive])}",
          name: "Test Vendor",
          currency: "USD"
        },
        action: :ingest,
        tenant: tenant.id,
        authorize?: false
      )

    payload =
      Map.merge(
        %{
          "bill_id" => "test-vb-#{System.unique_integer([:positive])}",
          "connection_id" => connection.id,
          "source_system" => "test",
          "vendor_id" => vendor.id,
          "currency" => "USD",
          "total_amount" => "500.00",
          "bill_date" => "2026-04-01",
          "approval_status" => "draft",
          "status" => "draft",
          "lines" => []
        },
        Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
      )

    if GlMutationRegistry.registered_spec?(VendorBillSpec) do
      actor =
        Actor.for_api_client(tenant,
          api_client_id: client.id,
          api_client_name: client.name,
          scopes: client.scopes
        )

      command_key = Ecto.UUID.generate()

      {:ok, result} =
        VendorBillWorkflow.process(
          tenant,
          payload,
          actor: actor,
          actor_provenance: [
            surface: :api,
            action: :create,
            idempotency_key: command_key,
            correlation_id: command_key,
            executor_id: "VendorBillControllerTest:create"
          ],
          quarantine?: false
        )

      bill = TenantRecords.get!(tenant.id, VendorBill, result.document_id)

      case Map.get(attrs, :approval_status, "draft") do
        "pending_approval" ->
          lifecycle_fixture!(tenant, actor, bill, :submit)

        "approved" ->
          update_attrs =
            attrs
            |> Map.take([:payment_status])
            |> Map.put(:approval_status, :approved)

          {:ok, updated} =
            VendorBillWorkflow.update(bill, update_attrs,
              actor: actor,
              tenant: tenant.id
            )

          updated

        "rejected" ->
          bill = lifecycle_fixture!(tenant, actor, bill, :submit)
          lifecycle_fixture!(tenant, actor, bill, :reject)

        "void" ->
          lifecycle_fixture!(tenant, actor, bill, :void)

        _status ->
          bill
      end
    else
      {:ok, result} = Reactor.run(VendorBillReactor, %{tenant: tenant, payload: payload})
      TenantRecords.get!(tenant.id, VendorBill, result.document_id)
    end
  end

  defp api_vendor_fixture(tenant) do
    Ledger.create_canonical_vendor!(
      %{
        tenant_id: tenant.id,
        source_system: "api",
        source_id: "vendor-bill-api-vendor-#{System.unique_integer([:positive])}",
        name: "Vendor Bill API Vendor",
        currency: "USD"
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp lifecycle_fixture!(tenant, actor, bill, action) do
    command_key = Ecto.UUID.generate()

    {:ok, updated} =
      VendorBillWorkflow.process(
        tenant,
        bill,
        actor: actor,
        actor_provenance: [
          surface: :api,
          action: action,
          target_document_id: bill.id,
          idempotency_key: command_key,
          correlation_id: command_key,
          executor_id: "VendorBillControllerTest:#{action}"
        ],
        quarantine?: false
      )

    updated
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
