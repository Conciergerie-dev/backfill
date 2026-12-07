# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.LinesEmissionTest do
  @moduledoc """
  Regression test: every line-bearing API entity must emit a `lines` array
  in list and show responses, populated from persisted document_lines.

  Guards against the previous gap where PurchaseOrder, Quote, SalesOrder,
  VendorCredit, and RefundReceipt API surfaces lacked nested lines.
  """

  use BackfillWeb.ConnCase, async: false

  alias Backfill.Documents.LinesPersistence
  alias Backfill.Documents.Versioning

  alias Backfill.Resources.Finance.{
    PurchaseOrder,
    Quote,
    RefundReceipt,
    SalesOrder,
    VendorCredit
  }

  import Backfill.ApiClientsFixtures

  @accounting_date ~D[2026-07-17]
  @recorded_at ~U[2026-07-17 12:00:00Z]

  @entities [
    {"PurchaseOrder", PurchaseOrder, "purchase_orders", "finance.purchase_order"},
    {"Quote", Quote, "quotes", "finance.quote"},
    {"SalesOrder", SalesOrder, "sales_orders", "finance.sales_order"},
    {"VendorCredit", VendorCredit, "vendor_credits", "finance.vendor_credit"},
    {"RefundReceipt", RefundReceipt, "refund_receipts", "finance.refund_receipt"}
  ]

  describe "API list/show responses include nested lines" do
    test "every newly line-bearing entity emits a lines array", %{conn: conn} do
      client = api_client_fixture()

      for {label, resource, path, document_type} <- @entities do
        record = create_document_with_lines!(client.tenant.id, resource, document_type)

        list_data =
          conn
          |> recycle()
          |> bearer_auth(client)
          |> get("/v1/#{path}")
          |> json_response(200)

        list_record = Enum.find(list_data["data"], &(&1["id"] == record.id))
        assert list_record, "#{label}: created record missing from list response"

        list_lines = list_record["data"]["lines"]
        assert is_list(list_lines), "#{label}: list response must include lines array"
        assert length(list_lines) == 1, "#{label}: expected one persisted line in list response"
        assert hd(list_lines)["line_key"] == "line_1"
        assert hd(list_lines)["description"] == "#{label} smoke test line"

        show_data =
          conn
          |> recycle()
          |> bearer_auth(client)
          |> get("/v1/#{path}/#{record.id}")
          |> json_response(200)

        show_lines = show_data["data"]["lines"]
        assert is_list(show_lines), "#{label}: show response must include lines array"
        assert length(show_lines) == 1, "#{label}: expected one persisted line in show response"
        assert hd(show_lines)["line_key"] == "line_1"
        assert hd(show_lines)["amount"] == "100.00"
      end
    end
  end

  defp create_document_with_lines!(tenant_id, resource, document_type) do
    record =
      resource
      |> Ash.Changeset.for_create(create_action(resource), document_attrs(resource, tenant_id))
      |> Ash.create!(tenant: tenant_id, authorize?: false)

    lines = [
      %{
        "line_key" => "line_1",
        "description" =>
          "#{inspect(resource) |> String.split(".") |> List.last()} smoke test line",
        "quantity" => "1",
        "unit_amount" => "100.00",
        "amount" => "100.00"
      }
    ]

    payload = %{
      "document_type" => document_type,
      "currency" => "USD",
      "total_amount" => "100.00",
      "document_date" => Date.to_iso8601(@accounting_date),
      "effective_date" => Date.to_iso8601(@accounting_date),
      "recorded_at" => DateTime.to_iso8601(@recorded_at),
      "line_items" => lines,
      "lines" => lines
    }

    {:ok, version} =
      Versioning.create_version(record, document_type, tenant_id,
        payload_map: payload,
        canonical: %{
          currency: "USD",
          total_amount: Decimal.new("100.00"),
          document_date: @accounting_date,
          effective_date: @accounting_date,
          recorded_at: @recorded_at
        }
      )

    {:ok, _persisted} =
      LinesPersistence.persist_lines(tenant_id, record.id, version.id, lines, authorize?: false)

    record
  end

  defp create_action(resource) when resource in [RefundReceipt, SalesOrder], do: :ingest
  defp create_action(_), do: :create

  defp document_attrs(PurchaseOrder, tenant_id) do
    %{
      tenant_id: tenant_id,
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      vendor_id: Ecto.UUID.generate(),
      expected_date: @accounting_date
    }
  end

  defp document_attrs(Quote, tenant_id) do
    %{
      tenant_id: tenant_id,
      currency: "USD",
      total_amount: Decimal.new("100.00")
    }
  end

  defp document_attrs(SalesOrder, tenant_id) do
    %{
      tenant_id: tenant_id,
      source_system: "api-lines-test",
      source_id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      issued_at: @recorded_at
    }
  end

  defp document_attrs(VendorCredit, tenant_id) do
    %{
      tenant_id: tenant_id,
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      vendor_id: Ecto.UUID.generate(),
      document_date: @accounting_date,
      effective_date: @accounting_date
    }
  end

  defp document_attrs(RefundReceipt, tenant_id) do
    %{
      tenant_id: tenant_id,
      source_system: "api-lines-test",
      source_id: Ecto.UUID.generate(),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: @accounting_date,
      effective_date: @accounting_date
    }
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end
end
