# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Attachments.ControllerTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.ApiClientsFixtures

  alias Backfill.Domains.Finance
  alias Backfill.Resources.Finance.Invoice

  setup do
    previous_storage_path = Application.get_env(:backfill_core, :local_storage_path)
    previous_storage_backend = Application.get_env(:backfill_core, :storage_backend)

    storage_path =
      Path.join(
        System.tmp_dir!(),
        "backfill-api-attachments-#{System.unique_integer([:positive])}"
      )

    Application.put_env(:backfill_core, :storage_backend, :local)
    Application.put_env(:backfill_core, :local_storage_path, storage_path)

    on_exit(fn ->
      reset_env(:local_storage_path, previous_storage_path)
      reset_env(:storage_backend, previous_storage_backend)
      File.rm_rf(storage_path)
    end)

    :ok
  end

  describe "POST /v1/attachments" do
    test "attaches a file and exposes it through list/show/download", %{conn: conn} do
      client = api_client_fixture()
      invoice = invoice_fixture(client.tenant)

      created =
        conn
        |> bearer_auth(client)
        |> post("/v1/attachments", %{
          "record_type" => "invoice",
          "record_id" => invoice.id,
          "filename" => "contract.pdf",
          "content_type" => "application/pdf",
          "base64_content" => Base.encode64("%PDF-1.4 contract")
        })
        |> json_response(201)

      assert created["object"] == "attachment"
      assert created["data"]["filename"] == "contract.pdf"
      attachment_id = created["id"]
      assert is_binary(attachment_id)

      # list
      list =
        conn
        |> bearer_auth(client)
        |> get("/v1/attachments?record_type=invoice&record_id=#{invoice.id}")
        |> json_response(200)

      assert list["object"] == "list"
      assert list["count"] == 1

      assert list["pagination"] == %{
               "page" => 1,
               "limit" => 50,
               "total_count" => 1,
               "has_more" => false
             }

      assert [%{"attachment_id" => ^attachment_id, "filename" => "contract.pdf"}] = list["data"]

      # show with content
      show =
        conn
        |> bearer_auth(client)
        |> get(
          "/v1/attachments/#{attachment_id}?record_type=invoice&record_id=#{invoice.id}&include_content=true"
        )
        |> json_response(200)

      assert show["data"]["filename"] == "contract.pdf"
      assert Base.decode64!(show["data"]["base64_content"]) == "%PDF-1.4 contract"

      # download raw bytes
      download_conn =
        conn
        |> bearer_auth(client)
        |> get(
          "/v1/attachments/#{attachment_id}/download?record_type=invoice&record_id=#{invoice.id}"
        )

      assert response(download_conn, 200) == "%PDF-1.4 contract"
      assert {"content-type", "application/pdf"} in download_conn.resp_headers

      # the dedicated table holds the row and it is dual-written to the inline column
      {:ok, refreshed} =
        Finance.get_canonical_invoice(invoice.id, tenant: client.tenant.id, authorize?: false)

      assert refreshed.attachment_filename == "contract.pdf"
    end

    test "rejects an unsupported record type with 422", %{conn: conn} do
      client = api_client_fixture()

      body =
        conn
        |> bearer_auth(client)
        |> post("/v1/attachments", %{
          "record_type" => "customer",
          "record_id" => Ash.UUID.generate(),
          "filename" => "x.pdf",
          "content_type" => "application/pdf",
          "base64_content" => Base.encode64("pdf")
        })
        |> json_response(422)

      assert body["status"] == "error"
      assert body["message"] =~ "Unsupported resource_type"
    end

    test "returns 404 for a missing owning record", %{conn: conn} do
      client = api_client_fixture()
      missing = Ash.UUID.generate()

      body =
        conn
        |> bearer_auth(client)
        |> post("/v1/attachments", %{
          "record_type" => "invoice",
          "record_id" => missing,
          "filename" => "x.pdf",
          "content_type" => "application/pdf",
          "base64_content" => Base.encode64("pdf")
        })
        |> json_response(404)

      assert body["code"] == "not_found"
      assert body["message"] =~ "invoice not found: #{missing}"
    end

    test "returns 403 when the client lacks write scope", %{conn: conn} do
      client = api_client_fixture(%{scopes: ["finance:read"]})
      invoice = invoice_fixture(client.tenant)

      body =
        conn
        |> bearer_auth(client)
        |> post("/v1/attachments", %{
          "record_type" => "invoice",
          "record_id" => invoice.id,
          "filename" => "x.pdf",
          "content_type" => "application/pdf",
          "base64_content" => Base.encode64("pdf")
        })
        |> json_response(403)

      assert body["code"] == "forbidden"
    end
  end

  describe "DELETE /v1/attachments/:id" do
    test "deletes an attachment", %{conn: conn} do
      client = api_client_fixture()
      invoice = invoice_fixture(client.tenant)

      attachment_id =
        conn
        |> bearer_auth(client)
        |> post("/v1/attachments", %{
          "record_type" => "invoice",
          "record_id" => invoice.id,
          "filename" => "doomed.pdf",
          "content_type" => "application/pdf",
          "base64_content" => Base.encode64("bytes")
        })
        |> json_response(201)
        |> Map.fetch!("id")

      deleted =
        conn
        |> bearer_auth(client)
        |> delete("/v1/attachments/#{attachment_id}?record_type=invoice&record_id=#{invoice.id}")
        |> json_response(200)

      assert deleted["deleted"] == true
      assert deleted["id"] == attachment_id

      list =
        conn
        |> bearer_auth(client)
        |> get("/v1/attachments?record_type=invoice&record_id=#{invoice.id}")
        |> json_response(200)

      assert list["data"] == []
      assert list["pagination"]["total_count"] == 0
      assert list["pagination"]["has_more"] == false
    end
  end

  defp invoice_fixture(tenant) do
    {:ok, invoice} =
      Ash.create(
        Invoice,
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "test-inv-#{System.unique_integer([:positive])}",
          document_number: "INV-#{System.unique_integer([:positive])}",
          document_type: "invoice",
          currency: "USD",
          total_amount: Decimal.new("100.00"),
          approval_status: "draft"
        },
        action: :create,
        tenant: tenant.id,
        authorize?: false
      )

    invoice
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end

  defp reset_env(key, nil), do: Application.delete_env(:backfill_core, key)
  defp reset_env(key, value), do: Application.put_env(:backfill_core, key, value)
end
