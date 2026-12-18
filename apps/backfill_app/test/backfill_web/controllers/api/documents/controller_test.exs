# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.Documents.ControllerTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.ApiClientsFixtures
  import Backfill.DocumentReviewFixtures
  import Backfill.TenantsFixtures, only: [create_default_chart: 1]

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

  describe "Qonto attachments" do
    defp qonto!(client, ref, settled_on, opts \\ []) do
      %{"id" => id} =
        build_conn()
        |> bearer_auth(client)
        |> post("/v1/documents", body(%{"external_reference" => ref}))
        |> json_response(201)

      qonto =
        %{
          "attachment_ids" => [ref],
          "bank_transaction_id" => Ecto.UUID.generate(),
          "settled_on" => settled_on
        }
        |> maybe_put("linked_at", Keyword.get(opts, :linked_at))

      Backfill.Repo.with_tenant(client.tenant.id, fn ->
        import Ecto.Query
        upload = Backfill.Repo.one!(from(u in Upload, where: u.id == ^id))
        updates = qonto_updates(Map.put(upload.meta, "qonto", qonto), opts)
        from(u in Upload, where: u.id == ^id) |> Backfill.Repo.update_all(set: updates)
      end)

      id
    end

    defp maybe_put(map, _key, nil), do: map
    defp maybe_put(map, key, value), do: Map.put(map, key, value)

    defp qonto_updates(meta, opts) do
      case Keyword.fetch(opts, :inserted_at) do
        {:ok, dt} -> [meta: meta, inserted_at: dt]
        :error -> [meta: meta]
      end
    end

    test "lists the attachments of operations since a day, with their status", %{client: client} do
      _old = qonto!(client, "qonto:att-old", "2026-11-30")
      new = qonto!(client, "qonto:att-new", "2026-12-10")

      listed =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/documents", %{"source" => "qonto", "since" => "2026-12-01"})
        |> json_response(200)

      assert [%{"id" => ^new, "status" => "processing", "qonto" => qonto}] = listed["data"]
      assert qonto["settled_on"] == "2026-12-10"
      assert Map.has_key?(hd(listed["data"]), "record_type")
    end

    test "an invalid day is refused", %{client: client} do
      for params <- [
            %{"source" => "qonto"},
            %{"source" => "qonto", "since" => "hier"},
            %{"source" => "qonto", "since" => ""},
            %{"source" => "qonto", "imported_since" => "hier"},
            %{"source" => "qonto", "imported_since" => ""},
            %{"source" => "qonto", "imported_since" => ["2026-12-18"]},
            %{"source" => "qonto", "since" => "2026-12-01", "imported_since" => "hier"},
            %{"source" => "qonto", "since" => "hier", "imported_since" => "2026-12-01"}
          ] do
        assert build_conn()
               |> bearer_auth(client)
               |> get("/v1/documents", params)
               |> json_response(422)
      end
    end

    test "lists attachments by imported_since with linked_at, inserted_at fallback, and combined since",
         %{client: client} do
      # Non-Qonto document uploaded today must not be listed
      build_conn()
      |> bearer_auth(client)
      |> post("/v1/documents", body(%{"external_reference" => "mail:other:doc.pdf"}))
      |> json_response(201)

      late =
        qonto!(client, "qonto:att-late", "2026-10-05",
          linked_at: "2026-12-18T02:15:00Z",
          inserted_at: ~U[2026-10-06 08:00:00.000000Z]
        )

      legacy_recent =
        qonto!(client, "qonto:att-legacy-recent", "2026-12-15",
          inserted_at: ~U[2026-12-18 01:00:00.000000Z]
        )

      _legacy_old =
        qonto!(client, "qonto:att-legacy-old", "2026-12-16",
          inserted_at: ~U[2026-12-17 23:59:59.000000Z]
        )

      listed =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/documents", %{"source" => "qonto", "imported_since" => "2026-12-18"})
        |> json_response(200)

      assert [%{"id" => ^late, "qonto" => late_qonto}, %{"id" => ^legacy_recent}] =
               listed["data"]

      assert late_qonto["settled_on"] == "2026-10-05"
      assert late_qonto["linked_at"] == "2026-12-18T02:15:00Z"

      combined =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/documents", %{
          "source" => "qonto",
          "since" => "2026-12-01",
          "imported_since" => "2026-12-18"
        })
        |> json_response(200)

      assert [%{"id" => ^legacy_recent}] = combined["data"]
    end

    test "serves the file of a Qonto attachment, never another company's", %{client: client} do
      id = qonto!(client, "qonto:att-file", "2026-12-10")

      conn = build_conn() |> bearer_auth(client) |> get("/v1/documents/#{id}/content")
      assert response(conn, 200) == "%PDF-1.4\nFacture\n"
      assert ["application/pdf" <> _] = get_resp_header(conn, "content-type")

      assert [~s(attachment; filename="facture.pdf") <> _] =
               get_resp_header(conn, "content-disposition")

      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]

      other = api_client_fixture(%{scopes: ["documents:write"]})

      assert build_conn()
             |> bearer_auth(other)
             |> get("/v1/documents/#{id}/content")
             |> json_response(404)
    end

    test "a document that is not a Qonto attachment has no content route", %{client: client} do
      %{"id" => id} =
        build_conn() |> bearer_auth(client) |> post("/v1/documents", body()) |> json_response(201)

      assert build_conn()
             |> bearer_auth(client)
             |> get("/v1/documents/#{id}/content")
             |> json_response(404)
    end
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
      assert Map.has_key?(shown, "proof")
      assert shown["proof"] == nil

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

  describe "POST /v1/documents/:id/approve" do
    setup %{client: client} do
      tenant = client.tenant
      create_default_chart(tenant.id)
      %{tenant: tenant}
    end

    defp extracted_invoice(overrides \\ %{}) do
      Map.merge(
        %{
          "document_type" => "invoice",
          "vendor_name" => "OVH",
          "customer_name" => "Client",
          "invoice_number" => "F-1",
          "invoice_date" => "2026-12-01",
          "currency" => "EUR",
          "total_amount" => 24.0
        },
        overrides
      )
    end

    defp deposited!(tenant, extracted, ref \\ @ref) do
      {_task, upload} =
        document_task!(tenant, extracted, meta: %{"external_reference" => ref})

      upload
    end

    defp approve(client, id) do
      build_conn() |> bearer_auth(client) |> post("/v1/documents/#{id}/approve", %{})
    end

    test "approves a purchase invoice as a vendor bill", %{client: client, tenant: tenant} do
      upload = deposited!(tenant, extracted_invoice())

      body = client |> approve(upload.id) |> json_response(200)

      assert body["id"] == upload.id
      assert body["object"] == "document"
      assert body["external_reference"] == @ref
      assert body["status"] == "approved"
      assert body["record_type"] == "vendor_bill"
      assert is_binary(body["record_id"])
      assert body["proof"] == "invoice"
      refute Map.has_key?(body, "merged")

      shown =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/documents/#{upload.id}")
        |> json_response(200)

      assert shown["record_id"] == body["record_id"]
      assert client |> approve(upload.id) |> json_response(200) == body
    end

    test "a receipt of an approved invoice is merged into its bill", %{
      client: client,
      tenant: tenant
    } do
      invoice = deposited!(tenant, extracted_invoice())
      %{"record_id" => bill_id} = client |> approve(invoice.id) |> json_response(200)

      receipt =
        deposited!(
          tenant,
          %{
            "document_type" => "receipt",
            "merchant_name" => "OVH",
            "receipt_date" => "2026-12-02",
            "currency" => "EUR",
            "receipt_total" => 24.0
          },
          "mail:recu.pdf"
        )

      body = client |> approve(receipt.id) |> json_response(200)
      assert body["record_id"] == bill_id
      assert body["merged"] == true
      assert body["proof"] == "receipt"

      found =
        build_conn()
        |> bearer_auth(client)
        |> get("/v1/documents", %{"external_reference" => "mail:recu.pdf"})
        |> json_response(200)

      assert found["proof"] == "receipt"
    end

    test "answers 409 with the status of a document not awaiting review", %{client: client} do
      %{"id" => id} =
        build_conn() |> bearer_auth(client) |> post("/v1/documents", body()) |> json_response(201)

      response = client |> approve(id) |> json_response(409)
      assert response["code"] == "document_not_awaiting_review"
      assert response["status"] == "processing"
    end

    test "answers 422 for a document that is not a purchase", %{client: client, tenant: tenant} do
      upload = deposited!(tenant, extracted_invoice(%{"vendor_name" => tenant.name}))

      assert client |> approve(upload.id) |> json_response(422) |> Map.fetch!("code") ==
               "document_type_not_supported"
    end

    test "answers 422 when the company has no expense account", %{client: client} do
      bare = api_client_fixture(%{scopes: ["documents:write"]})
      upload = deposited!(bare.tenant, extracted_invoice())

      assert bare |> approve(upload.id) |> json_response(422) |> Map.fetch!("code") ==
               "no_expense_account"

      _ = client
    end

    test "answers 409 for a probable duplicate", %{client: client, tenant: tenant} do
      first = deposited!(tenant, extracted_invoice())
      client |> approve(first.id) |> json_response(200)
      second = deposited!(tenant, extracted_invoice(%{"invoice_number" => "F-2"}), "mail:f2.pdf")

      assert client |> approve(second.id) |> json_response(409) |> Map.fetch!("code") ==
               "probable_duplicate"
    end

    test "unknown documents are 404 and approving requires documents:write", %{
      client: client,
      tenant: tenant
    } do
      assert client |> approve(Ecto.UUID.generate()) |> json_response(404) |> Map.fetch!("code") ==
               "not_found"

      upload = deposited!(tenant, extracted_invoice())
      reader = api_client_fixture(%{scopes: ["finance:read"], tenant: tenant})
      assert reader |> approve(upload.id) |> json_response(403)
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
