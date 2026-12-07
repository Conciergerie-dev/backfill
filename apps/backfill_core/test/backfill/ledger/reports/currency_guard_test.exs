# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.CurrencyGuardTest do
  use ExUnit.Case, async: true

  alias Backfill.Ledger.Reports.CurrencyGuard
  alias Backfill.Ledger.Reports.UnsupportedCurrencyError

  test "accepts empty and matching currency sets" do
    assert CurrencyGuard.ensure_only!("USD", [], "Revenue") == "USD"
    assert CurrencyGuard.ensure_only!("usd", ["USD", "usd"], "Revenue") == "USD"
  end

  test "rejects foreign, missing, and malformed currencies" do
    handler_id = "report-currency-test-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      handler_id,
      [:backfill, :currency, :mixed_aggregation_prevented],
      fn event, measurements, metadata, test_pid ->
        send(test_pid, {event, measurements, metadata})
      end,
      self()
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    assert_raise UnsupportedCurrencyError, ~r/EUR/, fn ->
      CurrencyGuard.ensure_only!("USD", ["USD", "EUR"], "Revenue")
    end

    assert_receive {[:backfill, :currency, :mixed_aggregation_prevented], %{count: 1},
                    %{report: "Revenue", expected_currency: "USD", currencies: ["EUR"]}}

    assert_raise UnsupportedCurrencyError, ~r"missing or invalid currency", fn ->
      CurrencyGuard.ensure_only!("USD", [nil, "not-a-code"], "Revenue")
    end
  end
end
