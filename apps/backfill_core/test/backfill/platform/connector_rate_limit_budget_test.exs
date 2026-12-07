# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorRateLimitBudgetTest do
  use Backfill.DataCase, async: false

  alias Backfill.Platform.ConnectorRateLimitBudget

  test "enforces connection-scoped budgets for connector HTTP requests" do
    runtime = runtime("acct_connection_budget")
    limit = ConnectorRateLimitBudget.default_policy()["connection"]["limit"]

    for _ <- 1..limit do
      assert :ok = ConnectorRateLimitBudget.check_http_budget!(runtime, %{})
    end

    assert_raise RuntimeError, ~r/Rate limit budget exceeded for connection/, fn ->
      ConnectorRateLimitBudget.check_http_budget!(runtime, %{})
    end
  end

  test "uses connector runtime rate limit policy instead of defaults" do
    runtime =
      runtime("acct_custom_budget")
      |> Map.put(:rate_limit_policy, %{
        "provider" => %{"limit" => 100, "intervalMs" => 1_000},
        "connection" => %{"limit" => 1, "intervalMs" => 1_000}
      })

    assert :ok = ConnectorRateLimitBudget.check_http_budget!(runtime, %{})

    assert_raise RuntimeError, ~r/Rate limit budget exceeded for connection/, fn ->
      ConnectorRateLimitBudget.check_http_budget!(runtime, %{})
    end
  end

  test "provider budget is shared across connector connections" do
    policy = %{"limit" => 2, "intervalMs" => 1_000}
    budget = ConnectorRateLimitBudget.budget(:provider, "stripe", "stripe", policy)

    assert {:ok, [_]} = ConnectorRateLimitBudget.consume([budget])
    assert {:ok, [_]} = ConnectorRateLimitBudget.consume([budget])

    assert {:error, blocked} = ConnectorRateLimitBudget.consume([budget])
    assert blocked.scope == "provider"
    assert blocked.scope_key == "stripe"
    assert blocked.retry_after_ms > 0
  end

  defp runtime(connection_id) do
    %{
      connection: %{
        id: Ecto.UUID.generate(),
        provider: "stripe",
        connector_key: "stripe",
        connection_id: connection_id
      }
    }
  end
end
