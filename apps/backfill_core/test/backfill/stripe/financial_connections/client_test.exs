# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Stripe.FinancialConnections.ClientTest do
  use ExUnit.Case, async: false

  alias Backfill.Stripe.FinancialConnections.Client

  @api_key "sk_test_fc"

  setup do
    test_pid = self()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        test_pid,
        {:stripe_request,
         %{
           method: conn.method,
           path: conn.request_path,
           query: conn.query_string,
           headers: conn.req_headers,
           body: body
         }}
      )

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(%{"id" => "ok"}))
    end

    Application.put_env(:backfill_core, :stripe_req_options, plug: plug, retry: false)

    on_exit(fn -> Application.delete_env(:backfill_core, :stripe_req_options) end)
  end

  test "creates a Financial Connections session" do
    Client.create_session(
      %{account_holder: %{type: "customer", customer: "cus_fc"}, permissions: ["balances"]},
      @api_key
    )

    assert_receive {:stripe_request, req}
    assert req.method == "POST"
    assert req.path == "/v1/financial_connections/sessions"
  end

  test "retrieves a Financial Connections account" do
    Client.get_account("fca_123", @api_key)

    assert_receive {:stripe_request,
                    %{method: "GET", path: "/v1/financial_connections/accounts/fca_123"}}
  end

  test "retrieves a platform customer" do
    Client.get_customer("cus_123", @api_key)

    assert_receive {:stripe_request, %{method: "GET", path: "/v1/customers/cus_123"}}
  end

  test "lists transactions with account query param" do
    Client.list_transactions("fca_123", %{"limit" => 50}, @api_key)

    assert_receive {:stripe_request, req}
    assert req.method == "GET"
    assert req.path == "/v1/financial_connections/transactions"
    assert req.query =~ "account=fca_123"
    assert req.query =~ "limit=50"
  end

  test "refreshes transactions" do
    Client.refresh_account("fca_123", ["transactions"], @api_key)

    assert_receive {:stripe_request, req}
    assert req.method == "POST"
    assert req.path == "/v1/financial_connections/accounts/fca_123/refresh"
    assert URI.decode(req.body) =~ "features[0]=transactions"
  end

  test "subscribes and unsubscribes transactions" do
    Client.subscribe_account("fca_sub", ["transactions"], @api_key)

    assert_receive {:stripe_request, req}
    assert req.method == "POST"
    assert req.path == "/v1/financial_connections/accounts/fca_sub/subscribe"
    assert URI.decode(req.body) =~ "features[0]=transactions"

    Client.unsubscribe_account("fca_sub", ["transactions"], @api_key)

    assert_receive {:stripe_request,
                    %{
                      method: "POST",
                      path: "/v1/financial_connections/accounts/fca_sub/unsubscribe"
                    }}
  end

  test "disconnects an account" do
    Client.disconnect_account("fca_disc", @api_key)

    assert_receive {:stripe_request,
                    %{
                      method: "POST",
                      path: "/v1/financial_connections/accounts/fca_disc/disconnect"
                    }}
  end
end
