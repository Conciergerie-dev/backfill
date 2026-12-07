# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BillingWebhookControllerTest do
  use BackfillWeb.ConnCase, async: false

  alias Backfill.Repo
  alias Backfill.Resources.Tenant
  alias Backfill.Webhooks.ProcessedWebhookEvent
  import Backfill.TenantsFixtures

  describe "POST /webhooks/billing" do
    test "returns 400 when stripe-signature header is missing", %{conn: conn} do
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> post("/webhooks/billing", ~s({"type":"test"}))

      assert json_response(conn, 400)["error"] =~ "Missing"
    end

    test "returns 401 for invalid signature", %{conn: conn} do
      original = Application.get_env(:backfill_core, :stripe_billing_webhook_secret)
      Application.put_env(:backfill_core, :stripe_billing_webhook_secret, "whsec_test_secret")

      on_exit(fn ->
        restore_env(:stripe_billing_webhook_secret, original)
      end)

      body = ~s({"id":"evt_invalid","type":"invoice.paid"})

      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> put_req_header("stripe-signature", "t=123,v1=invalidsig")
        |> post("/webhooks/billing", body)

      assert json_response(conn, 401)["error"] =~ "Invalid signature"
      refute Repo.get_by(ProcessedWebhookEvent, event_id: "stripe_billing:evt_invalid")
    end

    test "deduplicates processed Stripe billing events", %{conn: conn} do
      secret = put_billing_secret()
      stripe_event_id = "evt_billing_#{System.unique_integer([:positive])}"
      event = %{"id" => stripe_event_id, "type" => "some.ignored.event", "data" => %{}}

      first_conn = post_signed_event(conn, event, secret)

      assert %{"received" => true, "status" => "processed"} = json_response(first_conn, 200)

      state = Repo.get_by(ProcessedWebhookEvent, event_id: "stripe_billing:#{stripe_event_id}")
      assert state.status == "processed"
      assert state.attempts == 1

      replay_conn =
        conn
        |> recycle()
        |> post_signed_event(event, secret)

      assert %{"received" => true, "status" => "replay_ignored"} =
               json_response(replay_conn, 200)

      state = Repo.get_by(ProcessedWebhookEvent, event_id: "stripe_billing:#{stripe_event_id}")
      assert state.status == "processed"
      assert state.attempts == 2
    end

    test "returns 400 when signed Stripe event is missing id", %{conn: conn} do
      secret = put_billing_secret()
      conn = post_signed_event(conn, %{"type" => "some.ignored.event", "data" => %{}}, secret)

      assert json_response(conn, 400)["error"] == "Missing event id"
    end

    test "signed payment-link-shaped delivery without its sidecar fails closed", %{conn: conn} do
      secret = put_billing_secret()
      stripe_event_id = "evt_missing_link_#{System.unique_integer([:positive])}"

      event = %{
        "id" => stripe_event_id,
        "object" => "event",
        "type" => "checkout.session.completed",
        "data" => %{
          "object" => %{
            "id" => "cs_missing_#{System.unique_integer([:positive])}",
            "object" => "checkout.session",
            "metadata" => %{
              "backfill_invoice_id" => Ecto.UUID.generate(),
              "backfill_tenant_id" => Ecto.UUID.generate()
            }
          }
        }
      }

      response = post_signed_event(conn, event, secret)

      assert %{"received" => true, "status" => "processing_failed"} =
               json_response(response, 200)

      assert Repo.get_by!(ProcessedWebhookEvent,
               event_id: "stripe_billing:#{stripe_event_id}"
             ).status == "failed"
    end

    test "retired subscription events are acknowledged without changing tenants or sending mail",
         %{
           conn: conn
         } do
      tenant = tenant_fixture()
      secret = put_billing_secret()
      original_req_options = Application.get_env(:backfill_core, :stripe_req_options)

      Application.put_env(:backfill_core, :stripe_req_options,
        plug: fn _ -> flunk("unexpected Stripe request") end
      )

      on_exit(fn -> restore_env(:stripe_req_options, original_req_options) end)

      for type <-
            ~w(checkout.session.completed customer.subscription.created customer.subscription.updated customer.subscription.deleted invoice.payment_failed) do
        event = %{
          "id" => "evt_retired_#{System.unique_integer([:positive])}",
          "type" => type,
          "data" => %{
            "object" => %{
              "client_reference_id" => tenant.id,
              "metadata" => %{"tenant_id" => tenant.id, "plan" => "annual"},
              "customer" => "cus_legacy",
              "subscription" => "sub_legacy",
              "status" => "active"
            }
          }
        }

        assert %{"status" => "processed"} =
                 conn |> recycle() |> post_signed_event(event, secret) |> json_response(200)
      end

      reloaded = Repo.with_tenant(tenant.id, fn -> Repo.get!(Tenant, tenant.id) end)
      assert reloaded.name == tenant.name
      assert reloaded.updated_at == tenant.updated_at
      Swoosh.TestAssertions.assert_no_email_sent()
    end
  end

  defp put_billing_secret do
    original = Application.get_env(:backfill_core, :stripe_billing_webhook_secret)
    secret = "whsec_billing_test_#{System.unique_integer([:positive])}"
    Application.put_env(:backfill_core, :stripe_billing_webhook_secret, secret)

    on_exit(fn ->
      restore_env(:stripe_billing_webhook_secret, original)
    end)

    secret
  end

  defp post_signed_event(conn, event, secret) do
    body = Jason.encode!(event)

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("stripe-signature", stripe_signature(body, secret))
    |> post("/webhooks/billing", body)
  end

  defp stripe_signature(body, secret) do
    timestamp = System.system_time(:second)

    signature =
      :crypto.mac(:hmac, :sha256, secret, "#{timestamp}.#{body}")
      |> Base.encode16(case: :lower)

    "t=#{timestamp},v1=#{signature}"
  end

  defp restore_env(key, nil), do: Application.delete_env(:backfill_core, key)
  defp restore_env(key, value), do: Application.put_env(:backfill_core, key, value)
end
