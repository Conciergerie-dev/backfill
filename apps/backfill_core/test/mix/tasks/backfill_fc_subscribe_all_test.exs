# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Fc.SubscribeAllTest do
  use Backfill.DataCase, async: false

  import ExUnit.CaptureIO

  alias Backfill.Resources.Finance.BankAccount
  alias Backfill.TenantsFixtures

  @task Mix.Tasks.Backfill.Fc.SubscribeAll

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    account = bank_account_fixture(tenant)
    test_pid = self()

    plug = fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        test_pid,
        {:stripe_request, %{method: conn.method, path: conn.request_path, body: body}}
      )

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, Jason.encode!(%{"id" => "ok"}))
    end

    Application.put_env(:backfill_core, :stripe_req_options, plug: plug, retry: false)

    on_exit(fn -> Application.delete_env(:backfill_core, :stripe_req_options) end)

    %{account: account}
  end

  test "subscribes active FC accounts and can be rerun", %{account: account} do
    Mix.Task.reenable("backfill.fc.subscribe_all")

    output =
      capture_io(fn ->
        @task.run(["--api-key", "sk_test_task"])
      end)

    assert output =~ "subscribed=1 failed=0"

    path = "/v1/financial_connections/accounts/#{account.source_id}/subscribe"
    assert_receive {:stripe_request, %{method: "POST", path: ^path}}

    Mix.Task.reenable("backfill.fc.subscribe_all")

    capture_io(fn ->
      @task.run(["--api-key", "sk_test_task"])
    end)

    assert_receive {:stripe_request, %{method: "POST", path: ^path}}
  end

  defp bank_account_fixture(tenant) do
    source_id = "fca_#{System.unique_integer([:positive])}"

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
end
