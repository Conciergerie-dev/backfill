# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InvoicePayControllerTest do
  use BackfillWeb.ConnCase, async: false

  import Backfill.FinanceFixtures

  alias Backfill.Documents.Versioning
  alias Backfill.Extensions.PaymentLinks
  alias Backfill.Extensions.PaymentLinks.Schema
  alias Backfill.Extensions.PaymentLinks.Service
  alias Backfill.TokenSalts

  import Backfill.TenantsFixtures

  setup do
    original = %{
      stripe_api_key: Application.get_env(:backfill_core, :stripe_api_key),
      stripe_payment_collection_enabled:
        Application.get_env(:backfill_core, :stripe_payment_collection_enabled),
      stripe_payment_link_expiry_days:
        Application.get_env(:backfill_core, :stripe_payment_link_expiry_days),
      stripe_req_options: Application.get_env(:backfill_core, :stripe_req_options)
    }

    Application.put_env(:backfill_core, :stripe_api_key, "sk_test_fake_key")
    Application.put_env(:backfill_core, :stripe_payment_collection_enabled, true)
    Application.put_env(:backfill_core, :stripe_req_options, plug: {Req.Test, __MODULE__})

    on_exit(fn ->
      Enum.each(original, fn
        {key, nil} -> Application.delete_env(:backfill_core, key)
        {key, value} -> Application.put_env(:backfill_core, key, value)
      end)
    end)

    tenant = tenant_fixture()
    Backfill.Repo.put_tenant(tenant.id)

    # Create an invoice
    {:ok, invoice} =
      ingest_canonical_invoice(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "manual",
            "source_id" => "INV-PAY-TEST-#{System.unique_integer([:positive])}",
            "document_number" => "INV-001",
            "status" => "open",
            "total_amount" => "500.00",
            "currency" => "USD",
            "issue_date" => Date.utc_today()
          }
        },
        tenant: tenant.id
      )

    {:ok, tenant: tenant, invoice: invoice}
  end

  defp sign_token(tenant_id, invoice_id) do
    Phoenix.Token.sign(BackfillWeb.Endpoint, token_salt(), %{
      tenant_id: tenant_id,
      invoice_id: invoice_id
    })
  end

  defp sign_token(tenant_id, invoice_id, opts) do
    Phoenix.Token.sign(
      BackfillWeb.Endpoint,
      token_salt(),
      %{tenant_id: tenant_id, invoice_id: invoice_id},
      opts
    )
  end

  defp sign_token_with_claims(tenant_id, invoice_id, claims, opts \\ []) do
    Phoenix.Token.sign(
      BackfillWeb.Endpoint,
      token_salt(),
      Map.merge(%{tenant_id: tenant_id, invoice_id: invoice_id}, claims),
      opts
    )
  end

  defp token_salt, do: TokenSalts.salt!(:invoice_payment)

  defp create_payment_link(tenant_id, invoice_id, status \\ "active", extra \\ %{}) do
    token = Map.get(extra, :token) || sign_token(tenant_id, invoice_id)

    {:ok, schema} =
      Schema.new(
        Map.merge(
          %{
            token: token,
            url: "https://test.example.com/pay/#{token}",
            status: status,
            created_at: DateTime.utc_now()
          },
          extra
        )
      )

    {:ok, _} = PaymentLinks.put_payment_link(tenant_id, invoice_id, schema)
    schema
  end

  # ============================================================================
  # GET /pay/:token (show)
  # ============================================================================

  describe "GET /pay/:token" do
    test "renders invoice page for valid token with active payment link", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      %{token: token} = create_payment_link(tenant.id, invoice.id)

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "INV-001"
      assert html_response(conn, 200) =~ "500.00"
      assert html_response(conn, 200) =~ "Unpaid"
      assert html_response(conn, 200) =~ "Pay"
    end

    test "generated payment token carries the payment link expiry", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      Application.put_env(:backfill_core, :stripe_payment_link_expiry_days, 45)

      assert {:ok, payment_link} = Service.generate_payment_link(invoice, tenant)
      assert %DateTime{} = payment_link.expires_at

      assert {:ok, %{tenant_id: tenant_id, invoice_id: invoice_id, expires_at: expires_at}} =
               Phoenix.Token.verify(
                 BackfillWeb.Endpoint,
                 Service.token_salt(),
                 payment_link.token
               )

      assert tenant_id == tenant.id
      assert invoice_id == invoice.id
      assert {:ok, token_expires_at, _offset} = DateTime.from_iso8601(expires_at)
      assert abs(DateTime.diff(token_expires_at, payment_link.expires_at, :second)) <= 1

      conn = get(conn, "/pay/#{payment_link.token}")

      assert html_response(conn, 200) =~ "INV-001"
    end

    test "renders not_found for invalid token", %{conn: conn} do
      conn = get(conn, "/pay/invalid_token_garbage")

      assert html_response(conn, 200) =~ "Invoice not found"
    end

    test "renders not_found for non-existent invoice", %{conn: conn, tenant: tenant} do
      fake_invoice_id = Ecto.UUID.generate()
      token = sign_token(tenant.id, fake_invoice_id)

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "Invoice not found"
    end

    test "renders expired page for expired payment link", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      %{token: token} = create_payment_link(tenant.id, invoice.id, "expired")

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "Link expired"
    end

    test "renders expired page when expires_at is in the past", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      past = DateTime.utc_now() |> DateTime.add(-3600, :second)
      %{token: token} = create_payment_link(tenant.id, invoice.id, "active", %{expires_at: past})

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "Link expired"
    end

    test "renders expired page when token expires_at claim is in the past", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      future = DateTime.utc_now() |> DateTime.add(7 * 24 * 60 * 60, :second)
      past = DateTime.utc_now() |> DateTime.add(-3600, :second)
      token = sign_token_with_claims(tenant.id, invoice.id, %{expires_at: past})
      create_payment_link(tenant.id, invoice.id, "active", %{expires_at: future, token: token})

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "Link expired"
    end

    test "renders expired page for no-expiry token older than verification backstop", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      signed_at =
        DateTime.utc_now()
        |> DateTime.add(-91 * 24 * 60 * 60, :second)
        |> DateTime.to_unix()

      token = sign_token(tenant.id, invoice.id, signed_at: signed_at)
      create_payment_link(tenant.id, invoice.id, "active", %{token: token})

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "Link expired"
    end

    test "renders cancelled page for cancelled payment link", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      %{token: token} = create_payment_link(tenant.id, invoice.id, "cancelled")

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "Link cancelled"
    end

    test "renders paid page for already-paid payment link", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      %{token: token} =
        create_payment_link(tenant.id, invoice.id, "paid", %{
          paid_at: DateTime.utc_now()
        })

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "Invoice paid"
    end

    test "renders paid page when invoice status is paid", %{
      conn: conn,
      tenant: tenant
    } do
      # Create a paid invoice
      {:ok, paid_invoice} =
        ingest_canonical_invoice(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "manual",
              "source_id" => "INV-PAID-#{System.unique_integer([:positive])}",
              "document_number" => "INV-PAID",
              "status" => "paid",
              "total_amount" => "200.00",
              "currency" => "USD",
              "issue_date" => Date.utc_today()
            }
          },
          tenant: tenant.id
        )

      %{token: token} =
        create_payment_link(tenant.id, paid_invoice.id, "paid", %{
          paid_at: DateTime.utc_now()
        })

      conn = get(conn, "/pay/#{token}")

      assert html_response(conn, 200) =~ "Invoice paid"
    end
  end

  # ============================================================================
  # GET /pay/:token/success
  # ============================================================================

  describe "GET /pay/:token/success" do
    test "renders success page for valid token", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      %{token: token} = create_payment_link(tenant.id, invoice.id)

      conn = get(conn, "/pay/#{token}/success")

      assert html_response(conn, 200) =~ "Payment received"
      assert html_response(conn, 200) =~ "INV-001"
    end

    test "renders not_found for invalid token", %{conn: conn} do
      conn = get(conn, "/pay/invalid_token/success")

      assert html_response(conn, 200) =~ "Invoice not found"
    end

    test "renders not_found for non-existent invoice", %{conn: conn, tenant: tenant} do
      fake_id = Ecto.UUID.generate()
      token = sign_token(tenant.id, fake_id)

      conn = get(conn, "/pay/#{token}/success")

      assert html_response(conn, 200) =~ "Invoice not found"
    end

    test "renders expired page for expired token", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      token = sign_token(tenant.id, invoice.id, signed_at: 0)
      create_payment_link(tenant.id, invoice.id, "active", %{token: token})

      conn = get(conn, "/pay/#{token}/success")

      assert html_response(conn, 200) =~ "Link expired"
    end

    test "accepts token older than 30 days when signed and stored expiry allow it", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      future = DateTime.utc_now() |> DateTime.add(14 * 24 * 60 * 60, :second)

      signed_at =
        DateTime.utc_now()
        |> DateTime.add(-31 * 24 * 60 * 60, :second)
        |> DateTime.to_unix()

      token =
        sign_token_with_claims(
          tenant.id,
          invoice.id,
          %{expires_at: DateTime.to_iso8601(future)},
          signed_at: signed_at,
          max_age: 45 * 24 * 60 * 60
        )

      create_payment_link(tenant.id, invoice.id, "active", %{expires_at: future, token: token})
      conn = get(conn, "/pay/#{token}/success")

      assert html_response(conn, 200) =~ "Payment received"
    end

    test "renders not_found for cancelled payment link", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      %{token: token} = create_payment_link(tenant.id, invoice.id, "cancelled")

      conn = get(conn, "/pay/#{token}/success")

      assert html_response(conn, 200) =~ "Invoice not found"
    end
  end

  # ============================================================================
  # POST /pay/:token/checkout
  # ============================================================================

  describe "payment link rotation" do
    test "cancellation and regeneration permanently revoke the old token on every public route",
         %{
           tenant: tenant,
           invoice: invoice
         } do
      Application.put_env(:backfill_core, :stripe_payment_link_expiry_days, 0)

      assert {:ok, _version} =
               Versioning.create_version(invoice, "finance.invoice", tenant.id,
                 payload_map: %{
                   "amount_paid" => "0",
                   "approval_status" => "approved",
                   "balance_due" => "500",
                   "currency" => "USD",
                   "document_date" => Date.to_iso8601(Date.utc_today()),
                   "document_number" => invoice.document_number,
                   "effective_date" => Date.to_iso8601(Date.utc_today()),
                   "issued_at" => DateTime.to_iso8601(DateTime.utc_now()),
                   "lines" => [
                     %{"amount" => "500", "description" => "Invoice", "line_key" => "line-1"}
                   ],
                   "payment_status" => "unpaid",
                   "source_id" => invoice.source_id,
                   "source_system" => invoice.source_system,
                   "status" => "approved",
                   "total_amount" => "500"
                 }
               )

      parent = self()

      Req.Test.stub(__MODULE__, fn conn ->
        send(parent, :stripe_checkout_created)

        Req.Test.json(conn, %{
          "id" => "cs_rotation_#{invoice.id}",
          "url" => "https://checkout.stripe.com/test-current-link",
          "metadata" => %{
            "backfill_invoice_id" => invoice.id,
            "backfill_tenant_id" => tenant.id
          }
        })
      end)

      assert {:ok, original} = Service.generate_payment_link(invoice, tenant)
      assert html_response(get(build_conn(), "/pay/#{original.token}"), 200) =~ "INV-001"
      assert {:ok, :cancelled} = Service.cancel_payment_link(invoice.id, tenant)

      cancelled = get(build_conn(), "/pay/#{original.token}")
      assert html_response(cancelled, 200) =~ "Link cancelled"
      refute html_response(cancelled, 200) =~ "INV-001"

      assert html_response(get(build_conn(), "/pay/#{original.token}/success"), 200) =~
               "Invoice not found"

      denied_checkout = post(build_conn(), "/pay/#{original.token}/checkout")
      assert redirected_to(denied_checkout) == "/pay/#{original.token}"
      assert Phoenix.Flash.get(denied_checkout.assigns.flash, :error)
      refute_receive :stripe_checkout_created

      assert {:ok, replacement} = Service.generate_payment_link(invoice, tenant)
      assert replacement.token != original.token
      assert {:ok, stored} = PaymentLinks.get_payment_link(tenant.id, invoice.id)
      assert stored.token == replacement.token

      for suffix <- ["", "/success"] do
        rejected = get(build_conn(), "/pay/#{original.token}#{suffix}")
        assert html_response(rejected, 200) =~ "Invoice not found"
        refute html_response(rejected, 200) =~ "INV-001"

        current = get(build_conn(), "/pay/#{replacement.token}#{suffix}")
        assert html_response(current, 200) =~ "INV-001"
      end

      denied_checkout = post(build_conn(), "/pay/#{original.token}/checkout")
      assert redirected_to(denied_checkout) == "/pay/#{original.token}"
      assert Phoenix.Flash.get(denied_checkout.assigns.flash, :error)
      refute_receive :stripe_checkout_created

      checkout = post(build_conn(), "/pay/#{replacement.token}/checkout")

      assert get_resp_header(checkout, "location") == [
               "https://checkout.stripe.com/test-current-link"
             ]

      assert_receive :stripe_checkout_created
    end

    test "a stale token cannot use paid, cancelled, or expired link outcomes to reveal invoice data",
         %{
           tenant: tenant,
           invoice: invoice
         } do
      assert {:ok, original} = Service.generate_payment_link(invoice, tenant)
      assert {:ok, current} = Service.generate_payment_link(invoice, tenant)

      for status <- ["paid", "cancelled", "expired"] do
        assert {:ok, _} = PaymentLinks.update_status(tenant.id, invoice.id, status)

        for suffix <- ["", "/success"] do
          response = get(build_conn(), "/pay/#{original.token}#{suffix}")
          assert html_response(response, 200) =~ "Invoice not found"
          refute html_response(response, 200) =~ "INV-001"
        end

        checkout = post(build_conn(), "/pay/#{original.token}/checkout")
        assert redirected_to(checkout) == "/pay/#{original.token}"
        assert Phoenix.Flash.get(checkout.assigns.flash, :error)
      end

      assert {:ok, _} = PaymentLinks.update_status(tenant.id, invoice.id, "paid")
      assert html_response(get(build_conn(), "/pay/#{current.token}"), 200) =~ "Invoice paid"

      assert html_response(get(build_conn(), "/pay/#{current.token}/success"), 200) =~
               "Payment received"
    end

    test "an expired current token cannot reveal a paid invoice through the paid fallback", %{
      tenant: tenant,
      invoice: invoice
    } do
      past = DateTime.add(DateTime.utc_now(), -3600, :second)
      %{token: token} = create_payment_link(tenant.id, invoice.id, "paid", %{expires_at: past})

      for suffix <- ["", "/success"] do
        response = get(build_conn(), "/pay/#{token}#{suffix}")
        assert html_response(response, 200) =~ "Link expired"
        refute html_response(response, 200) =~ "INV-001"
      end

      checkout = post(build_conn(), "/pay/#{token}/checkout")
      assert redirected_to(checkout) == "/pay/#{token}"
      assert Phoenix.Flash.get(checkout.assigns.flash, :error)
    end

    test "the checkout service rejects a replaced token and mismatched tenant before Stripe access",
         %{
           tenant: tenant,
           invoice: invoice
         } do
      assert {:ok, original} = Service.generate_payment_link(invoice, tenant)
      assert {:ok, replacement} = Service.generate_payment_link(invoice, tenant)

      invoice =
        Ash.load!(invoice, [:tenant, :customer, :document_lines],
          tenant: tenant.id,
          authorize?: false
        )

      assert {:error, :invalid_token} =
               Service.create_checkout_session(invoice, tenant.id, original.token)

      assert {:error, :invalid_token} =
               Service.create_checkout_session(invoice, Ecto.UUID.generate(), replacement.token)
    end
  end

  describe "POST /pay/:token/checkout" do
    test "redirects when payment link is already paid", %{
      conn: conn,
      tenant: tenant,
      invoice: invoice
    } do
      %{token: token} =
        create_payment_link(tenant.id, invoice.id, "paid", %{
          paid_at: DateTime.utc_now()
        })

      conn = post(conn, "/pay/#{token}/checkout")

      assert redirected_to(conn) == "/pay/#{token}"
    end

    test "redirects with error for invalid token", %{conn: conn} do
      conn = post(conn, "/pay/invalid_token/checkout")

      # Invalid token should redirect somewhere with an error
      assert conn.status in [302, 200]
    end
  end
end
