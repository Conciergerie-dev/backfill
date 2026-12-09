# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Documents.ControllerTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.ApiClientsFixtures

  alias Backfill.Resources.Upload
  alias Backfill.Test.TenantRecords

  @ref "mail:3f2a9c:facture.pdf"

  setup do
    previous_mistral = Application.get_env(:backfill, Backfill.MistralClient)
    Application.put_env(:backfill, Backfill.MistralClient, api_key: "synthetic-key")
    on_exit(fn -> restore(:backfill, Backfill.MistralClient, previous_mistral) end)

    %{client: api_client_fixture(%{scopes: ["documents:write"]})}
  end

  defp body(overrides \\ %{}) do
    Map.merge(
      %{
        "filename" => "facture.pdf",
        "content_type" => "application/pdf",
        "base64_content" => Base.encode64("%PDF-1.4\nFacture\n"),
        "external_reference" => @ref,
        "document_type_hint" => "invoice",
        "source" => %{"origin" => "jarvis"}
      },
      overrides
    )
  end

  test "deposits a document, then answers 200 for the same reference", %{
    conn: conn,
    client: client
  } do
    created = conn |> bearer_auth(client) |> post("/v1/documents", body()) |> json_response(201)

    assert created["object"] == "document"
    assert created["external_reference"] == @ref
    assert created["status"] == "processing"
    assert is_binary(created["id"])

    again =
      build_conn() |> bearer_auth(client) |> post("/v1/documents", body()) |> json_response(200)

    assert again["id"] == created["id"]
  end

  test "requires the documents:write scope", %{conn: conn} do
    reader = api_client_fixture(%{scopes: ["finance:read"]})
    assert conn |> bearer_auth(reader) |> post("/v1/documents", body()) |> json_response(403)
    assert build_conn() |> post("/v1/documents", body()) |> json_response(401)
  end

  test "rejects invalid bodies with 422", %{conn: conn, client: client} do
    for invalid <- [
          Map.delete(body(), "external_reference"),
          body(%{"external_reference" => ""}),
          body(%{"external_reference" => String.duplicate("x", 256)}),
          body(%{"content_type" => "application/zip"}),
          body(%{"base64_content" => "not base64 !!"}),
          body(%{"document_type_hint" => "bank_statement"}),
          body(%{"source" => %{"note" => String.duplicate("x", 4_100)}})
        ] do
      assert build_conn()
             |> bearer_auth(client)
             |> post("/v1/documents", invalid)
             |> json_response(422)
    end

    assert TenantRecords.count(client.tenant.id, Upload) == 0
    _ = conn
  end

  test "rejects a decoded document over the size limit with 413", %{conn: conn, client: client} do
    big = Base.encode64(:binary.copy("x", 6_000_001))

    response =
      conn |> bearer_auth(client) |> post("/v1/documents", body(%{"base64_content" => big}))

    assert json_response(response, 413)["code"] == "document_too_large"
    assert TenantRecords.count(client.tenant.id, Upload) == 0
  end

  test "a body over the request parser limit is refused with 413", %{client: client} do
    big = Jason.encode!(body(%{"base64_content" => :binary.copy("A", 8_100_000)}))

    assert_error_sent(413, fn ->
      build_conn()
      |> bearer_auth(client)
      |> post("/v1/documents", big)
    end)

    assert TenantRecords.count(client.tenant.id, Upload) == 0
  end

  test "answers 503 and stores nothing when extraction is not configured", %{
    conn: conn,
    client: client
  } do
    Application.put_env(:backfill, Backfill.MistralClient, api_key: " ")

    response = conn |> bearer_auth(client) |> post("/v1/documents", body())

    assert json_response(response, 503)["code"] == "extraction_unavailable"
    assert TenantRecords.count(client.tenant.id, Upload) == 0
  end

  describe "GET /v1/documents" do
    test "reads a document by id and by external reference", %{conn: conn, client: client} do
      %{"id" => id} =
        conn |> bearer_auth(client) |> post("/v1/documents", body()) |> json_response(201)

      shown =
        build_conn() |> bearer_auth(client) |> get("/v1/documents/#{id}") |> json_response(200)

      assert shown["id"] == id
      assert shown["status"] == "processing"
      assert Map.has_key?(shown, "record_type")
      assert Map.has_key?(shown, "record_id")

      found =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/documents", %{"external_reference" => @ref})
        |> json_response(200)

      assert found["id"] == id
    end

    test "a finance:read key can read documents", %{conn: conn, client: client} do
      %{"id" => id} =
        conn |> bearer_auth(client) |> post("/v1/documents", body()) |> json_response(201)

      reader = api_client_fixture(%{scopes: ["finance:read"], tenant: client.tenant})

      assert build_conn()
             |> bearer_auth(reader)
             |> get("/v1/documents/#{id}")
             |> json_response(200)
    end

    test "unknown references and other companies' documents are 404", %{
      conn: conn,
      client: client
    } do
      other = api_client_fixture(%{scopes: ["documents:write"]})

      %{"id" => theirs} =
        conn |> bearer_auth(other) |> post("/v1/documents", body()) |> json_response(201)

      assert build_conn()
             |> bearer_auth(client)
             |> get("/v1/documents/#{theirs}")
             |> json_response(404)

      assert build_conn()
             |> bearer_auth(client)
             |> get("/v1/documents/not-a-uuid")
             |> json_response(404)

      assert build_conn()
             |> bearer_auth(client)
             |> get("/v1/documents", %{"external_reference" => "unknown"})
             |> json_response(404)
    end

    test "reading requires documents:write or finance:read", %{conn: conn} do
      reports = api_client_fixture(%{scopes: ["reports:read"]})

      assert conn
             |> bearer_auth(reports)
             |> get("/v1/documents", %{"external_reference" => @ref})
             |> json_response(403)
    end
  end

  defp bearer_auth(conn, client) do
    conn
    |> put_req_header("authorization", "Bearer #{client.token}")
    |> put_req_header("content-type", "application/json")
  end

  defp restore(app, key, nil), do: Application.delete_env(app, key)
  defp restore(app, key, value), do: Application.put_env(app, key, value)
end
