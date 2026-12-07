# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.ConfiguredFxRateProviderTest do
  use ExUnit.Case, async: false

  alias Backfill.Finance.ConfiguredFxRateProvider

  setup {Req.Test, :verify_on_exit!}

  setup do
    previous_url = Application.get_env(:backfill_core, :fx_rate_provider_url)
    previous_options = Application.get_env(:backfill_core, :fx_rate_provider_req_options)

    Application.put_env(
      :backfill_core,
      :fx_rate_provider_url,
      "https://rates.example.test/latest"
    )

    Application.put_env(:backfill_core, :fx_rate_provider_req_options,
      plug: {Req.Test, __MODULE__}
    )

    on_exit(fn ->
      restore_env(:fx_rate_provider_url, previous_url)
      restore_env(:fx_rate_provider_req_options, previous_options)
    end)
  end

  test "inverts standard base-to-symbol provider rates into canonical quotes" do
    Req.Test.expect(__MODULE__, fn conn ->
      assert conn.query_string =~ "base=USD"
      assert conn.query_string =~ "symbols=JPY%2CKWD"

      Req.Test.json(conn, %{
        "base" => "USD",
        "date" => "2026-07-10",
        "rates" => %{"JPY" => 147.5, "KWD" => 0.307}
      })
    end)

    assert {:ok, quotes} =
             ConfiguredFxRateProvider.fetch_rates(~D[2026-07-10], "usd", ["jpy", "kwd"])

    jpy = Enum.find(quotes, &(&1.from_currency == "JPY"))
    kwd = Enum.find(quotes, &(&1.from_currency == "KWD"))

    assert Decimal.equal?(
             Decimal.new(jpy.rate),
             Decimal.div(Decimal.new(1), Decimal.new("147.5"))
           )

    assert Decimal.equal?(
             Decimal.new(kwd.rate),
             Decimal.div(Decimal.new(1), Decimal.new("0.307"))
           )

    assert jpy.to_currency == "USD"
  end

  test "rejects a response with a different base currency" do
    Req.Test.expect(__MODULE__, fn conn ->
      Req.Test.json(conn, %{"base" => "EUR", "rates" => %{"JPY" => "160"}})
    end)

    assert {:error, {:unexpected_provider_base, "EUR"}} =
             ConfiguredFxRateProvider.fetch_rates(~D[2026-07-10], "USD", ["JPY"])
  end

  defp restore_env(key, nil), do: Application.delete_env(:backfill_core, key)
  defp restore_env(key, value), do: Application.put_env(:backfill_core, key, value)
end
