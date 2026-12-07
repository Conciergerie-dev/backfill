# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.PlatformFcWebhookControllerTest do
  use BackfillWeb.ConnCase, async: false

  alias Backfill.DataCase
  alias Backfill.Repo
  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.Stripe.FinancialConnections.EventHandler
  alias Backfill.TenantsFixtures
  alias Backfill.Webhooks.ProcessedWebhookEvent

  require Ash.Query

  @secret "whsec_platform_test"

  defmodule SuccessHandler do
    def handle_event(_event, tenant: tenant, source: :webhook), do: {:ok, %{tenant_id: tenant.id}}
  end

  defmodule TransientHandler do
    def handle_event(_event, tenant: _tenant, source: :webhook),
      do: {:error, :transient, :db_down}
  end

  defmodule CrashHandler do
    def handle_event(_event, tenant: _tenant, source: :webhook), do: raise("boom")
  end

  defmodule NotifyingHandler do
    def handle_event(event, tenant: tenant, source: :webhook) do
      :backfill_core
      |> Application.fetch_env!(:stripe_fc_webhook_test_pid)
      |> send({:fc_webhook_handler_called, event["id"], tenant.id})

      {:ok, %{tenant_id: tenant.id}}
    end
  end

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    original_handler = Application.get_env(:backfill_core, :stripe_fc_event_handler)
    original_env = Application.get_env(:backfill_core, :environment)
    original_req_options = Application.get_env(:backfill_core, :stripe_req_options)
    original_test_pid = Application.get_env(:backfill_core, :stripe_fc_webhook_test_pid)
    original_api_key = System.get_env("STRIPE_API_KEY")

    Repo.delete_all(Oban.Job)
    Application.put_env(:backfill_core, :stripe_fc_event_handler, SuccessHandler)

    on_exit(fn ->
      if original_handler do
        Application.put_env(:backfill_core, :stripe_fc_event_handler, original_handler)
      else
        Application.delete_env(:backfill_core, :stripe_fc_event_handler)
      end

      Application.put_env(:backfill_core, :environment, original_env)

      if original_req_options do
        Application.put_env(:backfill_core, :stripe_req_options, original_req_options)
      else
        Application.delete_env(:backfill_core, :stripe_req_options)
      end

      if original_test_pid do
        Application.put_env(:backfill_core, :stripe_fc_webhook_test_pid, original_test_pid)
      else
        Application.delete_env(:backfill_core, :stripe_fc_webhook_test_pid)
      end

      if original_api_key do
        System.put_env("STRIPE_API_KEY", original_api_key)
      else
        System.delete_env("STRIPE_API_KEY")
      end
    end)

    %{tenant: tenant}
  end

  test "processes valid signed events", %{conn: conn, tenant: tenant} do
    account = bank_account_fixture(tenant)
    event = refreshed_transactions_event(account.source_id)

    conn = post_event(conn, event)

    assert %{"received" => true, "status" => "processed"} = json_response(conn, 200)
    assert Repo.get_by(ProcessedWebhookEvent, event_id: event["id"]).status == "processed"
  end

  test "rejects invalid signatures", %{conn: conn, tenant: tenant} do
    account = bank_account_fixture(tenant)
    body = Jason.encode!(refreshed_transactions_event(account.source_id))

    conn =
      conn
      |> put_req_header("content-type", "application/json")
      |> put_req_header("stripe-signature", "t=1,v1=bad")
      |> post("/webhooks/stripe/financial_connections", body)

    assert %{"error" => "Invalid signature"} = json_response(conn, 401)
  end

  test "processed replays return ok without calling handler", %{conn: conn, tenant: tenant} do
    account = bank_account_fixture(tenant)
    event = refreshed_transactions_event(account.source_id)

    assert {:ok, _state} = ProcessedWebhookEvent.receive_event(event["id"])
    assert :ok = ProcessedWebhookEvent.mark_processed(event["id"])

    Application.put_env(:backfill_core, :stripe_fc_event_handler, CrashHandler)

    conn = post_event(conn, event)

    assert %{"received" => true, "status" => "replay_ignored"} = json_response(conn, 200)
  end

  test "transient handler failure leaves event received", %{conn: conn, tenant: tenant} do
    account = bank_account_fixture(tenant)
    event = refreshed_transactions_event(account.source_id)
    Application.put_env(:backfill_core, :stripe_fc_event_handler, TransientHandler)

    conn = post_event(conn, event)

    assert %{"error" => "Webhook processing failed"} = json_response(conn, 500)
    assert Repo.get_by(ProcessedWebhookEvent, event_id: event["id"]).status == "received"
  end

  test "handler crashes leave event received", %{conn: conn, tenant: tenant} do
    account = bank_account_fixture(tenant)
    event = refreshed_transactions_event(account.source_id)
    Application.put_env(:backfill_core, :stripe_fc_event_handler, CrashHandler)

    conn = post_event(conn, event)

    assert %{"error" => "Webhook processing failed"} = json_response(conn, 500)
    assert Repo.get_by(ProcessedWebhookEvent, event_id: event["id"]).status == "received"
  end

  test "received events re-run after a handler crash", %{conn: conn, tenant: tenant} do
    account = bank_account_fixture(tenant)
    event = refreshed_transactions_event(account.source_id)
    Application.put_env(:backfill_core, :stripe_fc_event_handler, CrashHandler)

    failed_conn = post_event(conn, event)

    assert %{"error" => "Webhook processing failed"} = json_response(failed_conn, 500)
    assert Repo.get_by(ProcessedWebhookEvent, event_id: event["id"]).status == "received"

    Application.put_env(:backfill_core, :stripe_fc_event_handler, NotifyingHandler)
    Application.put_env(:backfill_core, :stripe_fc_webhook_test_pid, self())

    retry_conn = post_event(conn, event)

    assert %{"received" => true, "status" => "processed"} = json_response(retry_conn, 200)
    assert_receive {:fc_webhook_handler_called, event_id, tenant_id}
    assert event_id == event["id"]
    assert tenant_id == tenant.id

    state = Repo.get_by(ProcessedWebhookEvent, event_id: event["id"])
    assert state.status == "processed"
    assert state.attempts == 2
  end

  test "unsupported FC events are acknowledged after tenant resolution", %{
    conn: conn,
    tenant: tenant
  } do
    account = bank_account_fixture(tenant)

    event =
      refreshed_transactions_event(account.source_id)
      |> Map.put("type", "financial_connections.account.refreshed_statements")

    Application.put_env(:backfill_core, :stripe_fc_event_handler, EventHandler)

    conn = post_event(conn, event)

    assert %{"received" => true, "status" => "processed"} = json_response(conn, 200)
    assert Repo.get_by(ProcessedWebhookEvent, event_id: event["id"]).status == "processed"
  end

  test "account.created without balance is acknowledged and queued for completion", %{
    conn: conn,
    tenant: tenant
  } do
    account_id = "fca_pending_#{System.unique_integer([:positive])}"

    event =
      account_created_event(account_id, "cus_fc") |> put_in(["data", "object", "balance"], nil)

    Application.put_env(:backfill_core, :stripe_fc_event_handler, EventHandler)

    Application.put_env(:backfill_core, :stripe_req_options,
      plug: stripe_customer_plug(tenant.id, self()),
      retry: false
    )

    System.put_env("STRIPE_API_KEY", "sk_test_platform")

    assert %{"received" => true, "status" => "processed"} =
             conn |> post_event(event) |> json_response(200)

    assert %{args: %{"fc_account_id" => ^account_id}} =
             Repo.get_by(Oban.Job, worker: "Backfill.Workers.FcAccountLinkWorker")

    assert Repo.get_by(ProcessedWebhookEvent, event_id: event["id"]).status == "processed"
  end

  test "balance refresh updates the resolved bank account", %{conn: conn, tenant: tenant} do
    account = bank_account_fixture(tenant)
    event = refreshed_balance_event(account.source_id)
    Application.put_env(:backfill_core, :stripe_fc_event_handler, EventHandler)

    conn = post_event(conn, event)

    assert %{"received" => true, "status" => "processed"} = json_response(conn, 200)

    updated = Ash.get!(BankAccount, account.id, tenant: tenant.id, authorize?: false)
    assert Decimal.equal?(updated.current_balance, Decimal.new("123.45"))
    assert Decimal.equal?(updated.available_balance, Decimal.new("120.00"))
    assert updated.balance_as_of
    assert Repo.get_by(ProcessedWebhookEvent, event_id: event["id"]).status == "processed"
  end

  test "account.created resolves tenant from customer metadata and provisions with GL", %{
    conn: conn,
    tenant: tenant
  } do
    fc_account_id = "fca_#{System.unique_integer([:positive])}"
    event = account_created_event(fc_account_id, "cus_fc")
    Application.put_env(:backfill_core, :stripe_fc_event_handler, EventHandler)

    Application.put_env(:backfill_core, :stripe_req_options,
      plug: stripe_customer_plug(tenant.id, self()),
      retry: false
    )

    System.put_env("STRIPE_API_KEY", "sk_test_platform")

    conn = post_event(conn, event)

    assert %{"received" => true, "status" => "processed"} = json_response(conn, 200)

    account =
      BankAccount
      |> Ash.Query.filter(
        source_system == "stripe_financial_connections" and source_id == ^fc_account_id
      )
      |> Ash.read_one!(tenant: tenant.id, authorize?: false)

    assert account.gl_account_id

    assert %{
             args: %{
               "bank_account_id" => bank_account_id,
               "tenant_id" => tenant_id,
               "trigger_source" => "webhook"
             }
           } = Repo.get_by(Oban.Job, worker: "Backfill.Workers.FcSyncWorker")

    assert bank_account_id == account.id
    assert tenant_id == tenant.id

    assert_receive {:stripe_request, %{method: "GET", path: "/v1/customers/cus_fc"}}

    subscribe_path = "/v1/financial_connections/accounts/#{fc_account_id}/subscribe"
    assert_receive {:stripe_request, %{method: "POST", path: ^subscribe_path}}
  end

  test "a signed event routes to exactly one tenant under the application role", %{
    conn: conn,
    tenant: tenant
  } do
    other = TenantsFixtures.tenant_fixture()
    account = bank_account_fixture(tenant)
    Application.put_env(:backfill_core, :stripe_fc_event_handler, NotifyingHandler)
    Application.put_env(:backfill_core, :stripe_fc_webhook_test_pid, self())

    DataCase.with_rls_role(fn ->
      event = refreshed_transactions_event(account.source_id)
      assert %{"status" => "processed"} = conn |> post_event(event) |> json_response(200)
      assert_receive {:fc_webhook_handler_called, event_id, tenant_id}
      assert {event_id, tenant_id} == {event["id"], tenant.id}

      bank_account_fixture(other, account.source_id)
      ambiguous = refreshed_transactions_event(account.source_id)

      assert %{"status" => "failed", "reason" => ":ambiguous_bank_account"} =
               build_conn() |> post_event(ambiguous) |> json_response(200)

      refute_received {:fc_webhook_handler_called, _, _}
    end)
  end

  test "unknown FC account is acknowledged as failed", %{conn: conn} do
    event = refreshed_transactions_event("fca_missing")

    conn = post_event(conn, event)

    assert %{"received" => true, "status" => "failed"} = json_response(conn, 200)
    assert Repo.get_by(ProcessedWebhookEvent, event_id: event["id"]).status == "failed"
  end

  test "prod ignores test-mode events before dedup", %{conn: conn} do
    Application.put_env(:backfill_core, :environment, :prod)
    event = refreshed_transactions_event("fca_testmode")

    conn = post_event(conn, event)

    assert %{"received" => true, "status" => "livemode_ignored"} = json_response(conn, 200)
    refute Repo.get_by(ProcessedWebhookEvent, event_id: event["id"])
  end

  defp bank_account_fixture(tenant, source_id \\ "fca_#{System.unique_integer([:positive])}") do
    Ash.create!(
      BankAccount,
      %{
        tenant_id: tenant.id,
        source_system: "stripe_financial_connections",
        source_id: source_id,
        institution_name: "StripeBank",
        name: "Checking",
        mask: "1234",
        account_type: "checking",
        currency: "USD",
        metadata: %{"fc_account_id" => source_id}
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp post_event(conn, event) do
    body = Jason.encode!(event)

    conn
    |> put_req_header("content-type", "application/json")
    |> put_req_header("stripe-signature", signature_header(body))
    |> post("/webhooks/stripe/financial_connections", body)
  end

  defp signature_header(body) do
    timestamp = System.system_time(:second)

    signature =
      :crypto.mac(:hmac, :sha256, @secret, "#{timestamp}.#{body}") |> Base.encode16(case: :lower)

    "t=#{timestamp},v1=#{signature}"
  end

  defp refreshed_transactions_event(fc_account_id) do
    %{
      "id" => "evt_#{System.unique_integer([:positive])}",
      "type" => "financial_connections.account.refreshed_transactions",
      "livemode" => false,
      "data" => %{
        "object" => %{
          "id" => fc_account_id,
          "transaction_refresh" => %{"id" => "fctxnref_123", "status" => "succeeded"}
        }
      }
    }
  end

  defp refreshed_balance_event(fc_account_id) do
    %{
      "id" => "evt_#{System.unique_integer([:positive])}",
      "type" => "financial_connections.account.refreshed_balance",
      "livemode" => false,
      "data" => %{
        "object" => %{
          "id" => fc_account_id,
          "balance" => %{
            "current" => %{"usd" => 12_345},
            "available" => %{"usd" => 12_000}
          }
        }
      }
    }
  end

  defp account_created_event(fc_account_id, customer_id) do
    %{
      "id" => "evt_#{System.unique_integer([:positive])}",
      "type" => "financial_connections.account.created",
      "livemode" => false,
      "data" => %{
        "object" => %{
          "id" => fc_account_id,
          "account_holder" => %{"type" => "customer", "customer" => customer_id},
          "balance" => %{
            "current" => %{"usd" => 12_345},
            "available" => %{"usd" => 12_000}
          },
          "currency" => "usd",
          "category" => "cash",
          "display_name" => "Operating Checking",
          "institution_name" => "StripeBank",
          "last4" => "4242",
          "permissions" => ["balances", "transactions"],
          "status" => "active",
          "subcategory" => "checking"
        }
      }
    }
  end

  defp stripe_customer_plug(tenant_id, test_pid) do
    fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        test_pid,
        {:stripe_request, %{method: conn.method, path: conn.request_path, body: body}}
      )

      response =
        case {conn.method, conn.request_path} do
          {"GET", "/v1/customers/cus_fc"} ->
            %{"id" => "cus_fc", "metadata" => %{"tenant_id" => tenant_id}}

          {"POST", "/v1/financial_connections/accounts/" <> _path} ->
            %{"id" => "ok"}
        end

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(response))
    end
  end
end
