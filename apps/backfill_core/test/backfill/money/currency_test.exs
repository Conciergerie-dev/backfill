# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.CurrencyTest do
  use ExUnit.Case, async: true

  alias Backfill.Money.Currency
  alias Backfill.Money.CurrencyError

  test "normalizes valid ISO codes and rejects missing or unknown codes" do
    assert {:ok, "EUR"} = Currency.normalize_code(" eur ")
    assert {:error, %CurrencyError{reason: :missing_currency}} = Currency.normalize_code(nil)
    assert {:error, %CurrencyError{reason: :invalid_currency}} = Currency.normalize_code("ZZZ")
  end

  test "emits telemetry when an unknown code is prevented" do
    handler_id = "currency-test-#{System.unique_integer([:positive])}"
    test_pid = self()

    :telemetry.attach_many(
      handler_id,
      [
        [:backfill, :currency, :unknown_currency],
        [:backfill, :currency, :currency_coercion_prevented]
      ],
      fn event, measurements, metadata, _config ->
        send(test_pid, {event, measurements, metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(handler_id) end)

    assert {:error, %CurrencyError{}} = Currency.normalize_code("NOPE")

    assert_receive {[:backfill, :currency, :unknown_currency], %{count: 1}, %{value: "\"NOPE\""}}

    assert_receive {[:backfill, :currency, :currency_coercion_prevented], %{count: 1},
                    %{value: "\"NOPE\""}}
  end

  test "uses ISO exponents for two, zero, and three decimal currencies" do
    assert Currency.exponent!("USD") == 2
    assert Currency.exponent!("EUR") == 2
    assert Currency.exponent!("JPY") == 0
    assert Currency.exponent!("KWD") == 3
  end

  test "rounds half-even at the currency exponent" do
    assert Currency.round!("10.225", "USD") == Decimal.new("10.22")
    assert Currency.round!("10.235", "USD") == Decimal.new("10.24")
    assert Currency.round!("10.5", "JPY") == Decimal.new("10")
    assert Currency.round!("11.5", "JPY") == Decimal.new("12")
    assert Currency.round!("1.2345", "KWD") == Decimal.new("1.234")
  end

  test "converts major and minor units without floating point" do
    assert Currency.major_units_to_minor!("12.34", "USD") == 1234
    assert Currency.major_units_to_minor!("1234", "JPY") == 1234
    assert Currency.major_units_to_minor!("12.345", "KWD") == 12_345
    assert Currency.major_units_to_minor!("-12.345", "KWD") == -12_345

    assert Currency.minor_units_to_major!(1234, "USD") == Decimal.new("12.34")
    assert Currency.minor_units_to_major!(1234, "JPY") == Decimal.new("1234")
    assert Currency.minor_units_to_major!(12_345, "KWD") == Decimal.new("12.345")
  end

  test "supports very large values and rejects floats" do
    assert Currency.major_units_to_minor!("900719925474099312.34", "USD") ==
             90_071_992_547_409_931_234

    assert {:error, %CurrencyError{reason: :invalid_amount}} =
             Currency.major_units_to_minor(1.25, "USD")
  end

  test "rejects non-finite decimal values" do
    for value <- ["NaN", "Infinity", "+Infinity", "-Infinity"] do
      assert {:error, %CurrencyError{reason: :invalid_amount}} = Currency.round(value, "USD")
    end

    assert {:error, %CurrencyError{reason: :invalid_amount}} =
             Currency.round(Decimal.new("NaN"), "USD")
  end

  test "constrains choices by capability while retaining historical values" do
    single = %{functional_currency: "CAD", currency_capability: :single_currency}
    enabled = %{functional_currency: "CAD", currency_capability: :foreign_documents}

    assert Currency.options(single, nil) == [{"CAD", "CAD"}]
    assert Currency.options(single, "jpy") == [{"CAD", "CAD"}, {"JPY (historical)", "JPY"}]
    assert {"JPY", "JPY"} in Currency.options(enabled, nil)
    assert {"KWD", "KWD"} in Currency.options(enabled, nil)
  end
end
