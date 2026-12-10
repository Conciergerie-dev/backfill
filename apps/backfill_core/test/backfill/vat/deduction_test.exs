# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.DeductionTest do
  use ExUnit.Case, async: true

  alias Backfill.Vat.Deduction

  defp d(value), do: Decimal.new(value)

  test "setting reads the stored form" do
    assert Deduction.setting(%{}) == :unset
    assert Deduction.setting(nil) == :unset
    assert Deduction.setting(%{"deduction" => "full"}) == :full
    assert Deduction.setting(%{deduction: "none"}) == :none

    assert {:partial, coefficient} =
             Deduction.setting(%{"deduction" => "partial", "coefficient" => "60"})

    assert Decimal.equal?(coefficient, d("60"))
    assert Deduction.setting(%{"deduction" => "partial"}) == :unset
    assert Deduction.setting(%{"deduction" => "maybe"}) == :unset
  end

  test "rate follows the setting and the allocation" do
    partial = {:partial, d("60")}

    for {setting, allocation, expected} <- [
          {:full, "exempt", "1"},
          {:full, "shared", "1"},
          {:none, "taxed", "0"},
          {:none, "shared", "0"},
          {partial, "taxed", "1"},
          {partial, "exempt", "0"},
          {partial, "shared", "0.6"},
          {partial, nil, "0.6"}
        ] do
      assert {:ok, rate} = Deduction.rate(setting, allocation)
      assert Decimal.equal?(rate, d(expected)), "#{inspect(setting)} #{inspect(allocation)}"
    end

    assert Deduction.rate(:unset, "shared") == {:error, :vat_deduction_unset}
  end

  test "split rounds the deductible part and keeps the rest" do
    assert {deductible, rest} = Deduction.split(d("1.82"), d("0.6"), "EUR")
    assert Decimal.equal?(deductible, d("1.09"))
    assert Decimal.equal?(rest, d("0.73"))
  end

  test "from_form validates the deduction and the coefficient" do
    assert Deduction.from_form(%{"deduction" => "full"}) == {:ok, %{"deduction" => "full"}}

    assert Deduction.from_form(%{"deduction" => "none", "coefficient" => "50"}) ==
             {:ok, %{"deduction" => "none"}}

    assert Deduction.from_form(%{"deduction" => "partial", "coefficient" => "60"}) ==
             {:ok, %{"deduction" => "partial", "coefficient" => "60"}}

    for coefficient <- ["120", "-1", "abc", ""] do
      assert Deduction.from_form(%{"deduction" => "partial", "coefficient" => coefficient}) ==
               {:error, :invalid_coefficient}
    end

    assert Deduction.from_form(%{"deduction" => "sometimes"}) == {:error, :invalid_deduction}
  end
end
