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

    test "reconciles Qonto-linked documents over HTTP (attach expense, VAT switch, unset VAT 422, pending match)",
         %{client: client, tenant: tenant} do
      alias Backfill.AccountsFixtures
      alias Backfill.Actor
      alias Backfill.Domains.{Banking, Ledger}
      alias Backfill.Finance.BankTransactionMutationService
      alias Backfill.Platform.ConnectionDefaults
      alias Backfill.Repo
      alias Backfill.Resources.Finance.Account
      alias Backfill.Resources.Upload
      import Ecto.Query

      Repo.query!("UPDATE tenants SET functional_currency = 'EUR' WHERE id = $1", [
        Ecto.UUID.dump!(tenant.id)
      ])

      tenant = %{tenant | functional_currency: "EUR"}
      _conn = ConnectionDefaults.ensure_api_connection_id!(tenant)
      {user, _t, tu} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
      ui_actor = Actor.new(user, tenant, tu)

      bank_gl =
        Account
        |> Ash.Query.for_read(:by_slot, %{slot: "cash"})
        |> Ash.read_one!(tenant: tenant.id)

      exp_acc =
        Account
        |> Ash.Query.for_read(:by_slot, %{slot: "expense"})
        |> Ash.read_one!(tenant: tenant.id)

      {:ok, bank_account} =
        Banking.ingest_bank_account(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "qonto",
              "source_id" => "qonto-http-acc",
              "institution_name" => "Qonto",
              "name" => "Compte Qonto",
              "account_type" => "checking",
              "currency" => "EUR",
              "gl_account_id" => bank_gl.id
            }
          },
          tenant: tenant.id,
          authorize?: false
        )

      link_qonto = fn upload, txn ->
        meta =
          Map.put(upload.meta || %{}, "qonto", %{
            "attachment_ids" => ["qonto-http-#{System.unique_integer([:positive])}"],
            "bank_transaction_id" => txn.id,
            "settled_on" => "2026-12-01",
            "linked_at" => "2026-12-01T10:00:00Z"
          })

        Repo.with_tenant(tenant.id, fn ->
          Upload
          |> where([u], u.tenant_id == ^tenant.id and u.id == ^upload.id)
          |> Repo.update_all(set: [meta: meta])
        end)
      end

      # 1. Posted expense without VAT -> attaches to existing Expense (merged: true)
      {:ok, txn_exp} =
        Banking.ingest_bank_transaction(
          %{
            tenant_id: tenant.id,
            bank_account_id: bank_account.id,
            canonical: %{
              "source_system" => "qonto",
              "source_id" => "qonto-http-exp",
              "amount" => Decimal.new("-24.00"),
              "currency" => "EUR",
              "posted_at" => ~U[2026-12-01 12:00:00Z],
              "description" => "OVH",
              "transaction_type" => "expense"
            }
          },
          tenant: tenant.id,
          authorize?: false
        )

      {:ok, posted} =
        BankTransactionMutationService.categorize_and_post(
          txn_exp,
          %{"transaction_type" => "expense", "expense_account_id" => exp_acc.id},
          tenant,
          actor: ui_actor,
          surface: :ui
        )

      upload_exp = deposited!(tenant, extracted_invoice(), "qonto:http-exp")
      link_qonto.(upload_exp, txn_exp)

      body_exp = client |> approve(upload_exp.id) |> json_response(200)
      assert body_exp["record_type"] == "expense"
      assert body_exp["record_id"] == posted.linked_document.id
      assert body_exp["merged"] == true
      assert client |> approve(upload_exp.id) |> json_response(200) == body_exp

      # 2. Posted expense with VAT + unset VAT setting -> 422 vat_deduction_unset
      {:ok, txn_vat} =
        Banking.ingest_bank_transaction(
          %{
            tenant_id: tenant.id,
            bank_account_id: bank_account.id,
            canonical: %{
              "source_system" => "qonto",
              "source_id" => "qonto-http-vat",
              "amount" => Decimal.new("-120.00"),
              "currency" => "EUR",
              "posted_at" => ~U[2026-12-01 12:00:00Z],
              "description" => "OVH VAT",
              "transaction_type" => "expense"
            }
          },
          tenant: tenant.id,
          authorize?: false
        )

      {:ok, _posted_vat} =
        BankTransactionMutationService.categorize_and_post(
          txn_vat,
          %{"transaction_type" => "expense", "expense_account_id" => exp_acc.id},
          tenant,
          actor: ui_actor,
          surface: :ui
        )

      upload_vat =
        deposited!(
          tenant,
          extracted_invoice(%{
            "invoice_number" => "F-VAT-1",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
          }),
          "qonto:http-vat"
        )

      link_qonto.(upload_vat, txn_vat)

      err_body = client |> approve(upload_vat.id) |> json_response(422)
      assert err_body["code"] == "vat_deduction_unset"

      # Configure VAT full -> succeeds with VAT switch
      Repo.query!("UPDATE tenants SET vat_settings = $1 WHERE id = $2", [
        %{"deduction" => "full"},
        Ecto.UUID.dump!(tenant.id)
      ])

      body_vat = client |> approve(upload_vat.id) |> json_response(200)
      assert body_vat["record_type"] == "vendor_bill"
      refute Map.has_key?(body_vat, "merged")

      assert Banking.get_bank_transaction!(txn_vat.id, tenant: tenant.id, authorize?: false).status ==
               :posted

      # 3) Pending transaction -> draft vendor bill linked as bill_payment
      {:ok, txn_pending} =
        Banking.ingest_bank_transaction(
          %{
            tenant_id: tenant.id,
            bank_account_id: bank_account.id,
            canonical: %{
              "source_system" => "qonto",
              "source_id" => "qonto-http-pending",
              "amount" => Decimal.new("-72.00"),
              "currency" => "EUR",
              "posted_at" => ~U[2026-12-01 12:00:00Z],
              "description" => "OVH Pending",
              "transaction_type" => "expense"
            }
          },
          tenant: tenant.id,
          authorize?: false
        )

      upload_pending =
        deposited!(
          tenant,
          extracted_invoice(%{
            "invoice_number" => "F-PENDING-1",
            "total_amount" => 72.0,
            "subtotal" => 72.0,
            "tax_amount" => 0.0
          }),
          "qonto:http-pending"
        )

      link_qonto.(upload_pending, txn_pending)

      body_pending = client |> approve(upload_pending.id) |> json_response(200)
      assert body_pending["record_type"] == "vendor_bill"
      refute Map.has_key?(body_pending, "merged")

      matched_txn =
        Banking.get_bank_transaction!(txn_pending.id, tenant: tenant.id, authorize?: false)

      assert matched_txn.status == :pending
      assert matched_txn.transaction_type == "bill_payment"
      assert matched_txn.metadata["matched_vendor_bill_id"] == body_pending["record_id"]

      # 4) Closed accounting period during VAT switch -> 422 period_closed
      {:ok, txn_closed} =
        Banking.ingest_bank_transaction(
          %{
            tenant_id: tenant.id,
            bank_account_id: bank_account.id,
            canonical: %{
              "source_system" => "qonto",
              "source_id" => "qonto-http-closed",
              "amount" => Decimal.new("-120.00"),
              "currency" => "EUR",
              "posted_at" => ~U[2026-12-01 12:00:00Z],
              "description" => "OVH Closed",
              "transaction_type" => "expense"
            }
          },
          tenant: tenant.id,
          authorize?: false
        )

      {:ok, _posted_closed} =
        BankTransactionMutationService.categorize_and_post(
          txn_closed,
          %{"transaction_type" => "expense", "expense_account_id" => exp_acc.id},
          tenant,
          actor: ui_actor,
          surface: :ui
        )

      Repo.query!(
        "UPDATE tenants SET books_closed_through = $1, closing_date_enforcement = 'hard_block' WHERE id = $2",
        [~D[2026-11-30], Ecto.UUID.dump!(tenant.id)]
      )

      upload_closed =
        deposited!(
          tenant,
          extracted_invoice(%{
            "invoice_number" => "F-CLOSED-1",
            "invoice_date" => "2026-11-28",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
          }),
          "qonto:http-closed"
        )

      link_qonto.(upload_closed, txn_closed)

      closed_err = client |> approve(upload_closed.id) |> json_response(422)
      assert closed_err["code"] == "period_closed"

      # 5) Malformed OCR date & missing supplier during VAT switch -> 422 (not 500)
      Repo.query!("UPDATE tenants SET books_closed_through = NULL WHERE id = $1", [
        Ecto.UUID.dump!(tenant.id)
      ])

      upload_bad_date =
        deposited!(
          tenant,
          extracted_invoice(%{
            "invoice_number" => "F-BAD-DATE-1",
            "invoice_date" => "18/12/2026",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
          }),
          "qonto:http-bad-date"
        )

      link_qonto.(upload_bad_date, txn_closed)

      bad_date_err = client |> approve(upload_bad_date.id) |> json_response(422)
      assert bad_date_err["code"] == "invalid_payload"

      upload_no_vendor =
        deposited!(
          tenant,
          extracted_invoice(%{
            "vendor_name" => nil,
            "invoice_number" => "F-NO-VENDOR-1",
            "invoice_date" => "2026-12-01",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
          }),
          "qonto:http-no-vendor"
        )

      link_qonto.(upload_no_vendor, txn_closed)

      no_vendor_err = client |> approve(upload_no_vendor.id) |> json_response(422)
      assert no_vendor_err["code"] == "document_approval_party_required"

      # 6) Ambiguous supplier name -> 409 document_approval_reference_changed
      for suffix <- ["a", "b"] do
        {:ok, _v} =
          Ledger.create_canonical_vendor(
            %{
              tenant_id: tenant.id,
              canonical: %{
                "source_system" => "manual",
                "source_id" => "ambiguous-vendor-#{suffix}",
                "name" => "Ambiguous SAS"
              }
            },
            tenant: tenant.id,
            actor: ui_actor
          )
      end

      upload_ambiguous =
        deposited!(
          tenant,
          extracted_invoice(%{
            "vendor_name" => "Ambiguous SAS",
            "invoice_number" => "F-AMB-1",
            "invoice_date" => "2026-12-01",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
          }),
          "qonto:http-ambiguous"
        )

      link_qonto.(upload_ambiguous, txn_closed)

      ambiguous_err = client |> approve(upload_ambiguous.id) |> json_response(409)
      assert ambiguous_err["code"] == "document_approval_reference_changed"

      # 7) Inactive bank GL account during VAT switch -> 422 bank_transaction_account_dependency_inactive
      Repo.query!(
        "UPDATE finance_accounts SET active = false WHERE id = $1",
        [Ecto.UUID.dump!(bank_gl.id)]
      )

      upload_inactive_gl =
        deposited!(
          tenant,
          extracted_invoice(%{
            "vendor_name" => "OVH",
            "invoice_number" => "F-INACTIVE-GL-1",
            "invoice_date" => "2026-12-01",
            "total_amount" => 120.0,
            "subtotal" => 100.0,
            "tax_amount" => 20.0,
            "tax_breakdown" => [%{"rate" => 20, "taxable_amount" => 100.0, "tax_amount" => 20.0}]
          }),
          "qonto:http-inactive-gl"
        )

      link_qonto.(upload_inactive_gl, txn_closed)

      inactive_gl_err = client |> approve(upload_inactive_gl.id) |> json_response(422)
      assert inactive_gl_err["code"] == "bank_transaction_account_dependency_inactive"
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
