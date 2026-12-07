# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.SettlementInvariantsTest do
  use BackfillWeb.ConnCase, async: false

  import Ecto.Query
  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.{Finance, Ledger}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion}
  alias Backfill.Resources.Finance.{Account, Invoice, VendorBill}
  alias Backfill.TenantContext
  alias Backfill.TenantsFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    client = api_client_fixture(%{tenant: tenant, scopes: ["finance:read", "finance:write"]})
    TenantContext.put(tenant.id)

    customer =
      Finance.create_canonical_customer!(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => Ecto.UUID.generate(),
            "name" => "API settlement customer",
            "currency" => "USD"
          }
        },
        tenant: tenant.id,
        authorize?: false
      )

    vendor =
      Ledger.create_canonical_vendor!(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: Ecto.UUID.generate(),
          name: "API settlement vendor",
          currency: "USD"
        },
        tenant: tenant.id,
        authorize?: false
      )

    accounts =
      Repo.with_tenant(tenant.id, fn ->
        Repo.all(from(a in Account, where: a.tenant_id == ^tenant.id)) |> Map.new(&{&1.slot, &1})
      end)

    %{tenant: tenant, client: client, customer: customer, vendor: vendor, accounts: accounts}
  end

  for kind <- [:invoice, :vendor_bill] do
    @kind kind

    test "#{kind}: HTTP completion applies allocations and blocks deletion of settled documents",
         c do
      document_id = create_document(c, @kind)
      payload = payment_payload(c, @kind, document_id) |> Map.put("status", "pending")
      created = request(c) |> post(payment_path(@kind), payload) |> json_response(201)
      payment_id = created["id"]
      assert_balance(c, @kind, document_id, "0", "100")

      completed =
        if @kind == :invoice do
          request(c) |> post("/v1/payments/#{payment_id}/confirm")
        else
          request(c) |> put("/v1/bill_payments/#{payment_id}", %{"status" => "completed"})
        end

      assert json_response(completed, 200)["data"]["status"] == "completed"
      assert_balance(c, @kind, document_id, "40", "60")

      denied =
        request(c) |> delete("#{document_path(@kind)}/#{document_id}") |> json_response(409)

      assert denied["code"] == "conflict"
      assert_balance(c, @kind, document_id, "40", "60")

      # BillPayments exposes HTTP deletion; Payment withdrawals are exercised
      # through the native workflow and UI because no REST delete route exists.
      if @kind == :vendor_bill do
        request(c) |> delete("#{payment_path(@kind)}/#{payment_id}") |> json_response(200)
        assert_balance(c, @kind, document_id, "0", "100")
        request(c) |> delete("#{document_path(@kind)}/#{document_id}") |> json_response(200)
      end
    end

    test "#{kind}: mixed currency allocations return actionable validation errors", c do
      document_id = create_document(c, @kind, "EUR")

      response =
        request(c)
        |> post(payment_path(@kind), payment_payload(c, @kind, document_id))
        |> json_response(422)

      assert inspect(response) =~ "currencies must match the company currency"
      assert_balance(c, @kind, document_id, "0", "100")
    end

    test "#{kind}: voided documents reject payment applications with conflict", c do
      document_id = create_document(c, @kind)
      request(c) |> delete("#{document_path(@kind)}/#{document_id}") |> json_response(200)

      response =
        request(c)
        |> post(payment_path(@kind), payment_payload(c, @kind, document_id))
        |> json_response(409)

      assert response["code"] == "conflict"
      assert inspect(response) =~ "voided"
      assert_balance(c, @kind, document_id, "0", "100")
    end

    test "#{kind}: partial update retries keep their accepted input after settlement", c do
      document_id = create_document(c, @kind)
      path = "#{document_path(@kind)}/#{document_id}"
      key = Ecto.UUID.generate()
      params = %{"total_amount" => "125"}

      request(c)
      |> put_req_header("idempotency-key", key)
      |> put(path, params)
      |> json_response(200)

      assert_balance(c, @kind, document_id, "0", "125")

      request(c)
      |> post(payment_path(@kind), payment_payload(c, @kind, document_id))
      |> json_response(201)

      assert_balance(c, @kind, document_id, "40", "85")
      accepted = document_history(c, document_id)

      request(c)
      |> put_req_header("idempotency-key", key)
      |> put(path, params)
      |> json_response(200)

      assert_balance(c, @kind, document_id, "40", "85")
      assert document_history(c, document_id) == accepted

      request(c)
      |> put_req_header("idempotency-key", key)
      |> put(path, Map.put(params, "total_amount", "126"))
      |> json_response(409)

      assert document_history(c, document_id) == accepted
    end
  end

  defp document_history(c, document_id) do
    Repo.with_tenant(c.tenant.id, fn ->
      versions =
        Repo.all(
          from(v in CanonicalVersion,
            where: v.tenant_id == ^c.tenant.id and v.document_id == ^document_id,
            order_by: v.id,
            select: {v.id, v.payload_hash, v.latest}
          )
        )

      mutations =
        Repo.all(
          from(m in CanonicalMutation,
            where: m.tenant_id == ^c.tenant.id and m.document_id == ^document_id,
            order_by: m.id,
            select: {m.id, m.intent_digest, m.mutation_digest}
          )
        )

      {versions, mutations}
    end)
  end

  defp request(c) do
    build_conn()
    |> put_req_header("authorization", "Bearer #{c.client.token}")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("idempotency-key", Ecto.UUID.generate())
  end

  defp create_document(c, kind, currency \\ "USD") do
    id = Ecto.UUID.generate()
    account = Map.fetch!(c.accounts, if(kind == :invoice, do: "revenue", else: "expense"))

    payload = %{
      "source_id" => id,
      "invoice_id" => id,
      "bill_id" => id,
      "document_number" => id,
      "customer_id" => c.customer.id,
      "vendor_id" => c.vendor.id,
      "currency" => currency,
      "total_amount" => "100",
      "amount_paid" => "0",
      "balance_due" => "100",
      "amount_remaining" => "100",
      "status" => "draft",
      "approval_status" => "draft",
      "payment_status" => "unpaid",
      "issued_at" => "2026-10-01T08:00:00Z",
      "document_date" => "2026-10-01",
      "bill_date" => "2026-10-01",
      "effective_date" => "2026-10-01",
      "lines" => [
        %{
          "line_key" => "line",
          "line_ref" => "line",
          "description" => "API settlement",
          "amount" => "100",
          "account_id" => account.id,
          "line_type" => "product",
          "quantity" => "1",
          "unit_amount" => "100"
        }
      ]
    }

    request(c) |> post(document_path(kind), payload) |> json_response(201) |> Map.fetch!("id")
  end

  defp payment_payload(c, :invoice, id) do
    %{
      "customer_id" => c.customer.id,
      "amount" => "40",
      "currency" => "USD",
      "status" => "completed",
      "deposit_to_account_id" => c.accounts["cash"].id,
      "occurred_at" => "2026-10-01T08:00:00Z",
      "allocations" => [
        %{"invoice_id" => id, "amount" => "40", "allocated_at" => "2026-10-01T08:00:00Z"}
      ]
    }
  end

  defp payment_payload(c, :vendor_bill, id) do
    %{
      "vendor_id" => c.vendor.id,
      "amount" => "40",
      "currency" => "USD",
      "status" => "completed",
      "payment_account_id" => c.accounts["cash"].id,
      "payment_date" => "2026-10-01",
      "allocations" => [%{"bill_id" => id, "amount" => "40", "allocated_on" => "2026-10-01"}]
    }
  end

  defp payment_path(:invoice), do: "/v1/payments"
  defp payment_path(:vendor_bill), do: "/v1/bill_payments"
  defp document_path(:invoice), do: "/v1/invoices"
  defp document_path(:vendor_bill), do: "/v1/vendor_bills"

  defp assert_balance(c, kind, id, paid, remaining) do
    resource = if kind == :invoice, do: Invoice, else: VendorBill
    document = Repo.with_tenant(c.tenant.id, fn -> Repo.get!(resource, id) end)
    assert Decimal.eq?(document.amount_paid, paid)

    assert Decimal.eq?(
             Map.fetch!(
               document,
               if(kind == :invoice, do: :balance_due, else: :amount_remaining)
             ),
             remaining
           )
  end
end
