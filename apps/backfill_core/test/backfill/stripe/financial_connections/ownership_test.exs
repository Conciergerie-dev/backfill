# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Stripe.FinancialConnections.OwnershipTest do
  use ExUnit.Case, async: false

  alias Backfill.Stripe.FinancialConnections.Ownership

  setup do
    old_options = Application.get_env(:backfill_core, :stripe_req_options)

    on_exit(fn ->
      if old_options,
        do: Application.put_env(:backfill_core, :stripe_req_options, old_options),
        else: Application.delete_env(:backfill_core, :stripe_req_options)
    end)

    :ok
  end

  test "requires an unambiguous customer account holder" do
    for holder <- [
          nil,
          %{},
          %{"type" => "account", "customer" => "cus_owned"},
          %{"type" => "customer", "customer" => %{"id" => "cus_owned"}}
        ] do
      stub_responses(%{"fca_owned" => %{"id" => "fca_owned", "account_holder" => holder}})

      assert {:error, :account_ownership_mismatch} =
               Ownership.fetch_account("fca_owned", "tenant_owned", "sk_test")
    end
  end

  test "requires the server-fetched customer's matching identity, tenant and purpose" do
    account = %{
      "id" => "fca_owned",
      "account_holder" => %{"type" => "customer", "customer" => "cus_owned"}
    }

    for customer <- [
          %{"id" => "cus_owned"},
          %{"id" => "cus_owned", "metadata" => %{"tenant_id" => "tenant_owned"}},
          %{
            "id" => "cus_other",
            "metadata" => %{
              "tenant_id" => "tenant_owned",
              "purpose" => "platform_financial_connections"
            }
          },
          %{
            "id" => "cus_owned",
            "metadata" => %{
              "tenant_id" => "tenant_other",
              "purpose" => "platform_financial_connections"
            }
          }
        ] do
      stub_responses(%{"fca_owned" => account, "cus_owned" => customer})

      assert {:error, :account_ownership_mismatch} =
               Ownership.fetch_account("fca_owned", "tenant_owned", "sk_test")
    end
  end

  test "rejects mismatched returned account identities" do
    stub_responses(%{"fca_requested" => %{"id" => "fca_other"}})

    assert {:error, :account_ownership_mismatch} =
             Ownership.fetch_account("fca_requested", "tenant_owned", "sk_test")
  end

  test "treats a missing account as a permanent ownership failure" do
    Application.put_env(:backfill_core, :stripe_req_options,
      retry: false,
      plug: fn conn -> Plug.Conn.send_resp(conn, 404, "not found") end
    )

    assert {:error, :account_ownership_mismatch} =
             Ownership.fetch_account("fca_missing", "tenant_owned", "sk_test")
  end

  test "keeps provider failures retryable without returning any authorized batch" do
    Application.put_env(:backfill_core, :stripe_req_options,
      retry: false,
      plug: fn conn -> Plug.Conn.send_resp(conn, 503, "unavailable") end
    )

    assert {:error, {:api_error, 503, _}} =
             Ownership.fetch_accounts(["fca_owned"], "tenant_owned", "sk_test")
  end

  defp stub_responses(responses) do
    Application.put_env(:backfill_core, :stripe_req_options,
      retry: false,
      plug: fn conn -> Req.Test.json(conn, Map.fetch!(responses, List.last(conn.path_info))) end
    )
  end
end
