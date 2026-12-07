# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Cldr.Number do
  @moduledoc """
  Minimal number formatting compatibility for the report views.

  ExMoney 6 depends on Localize, which ships generated parser modules with the
  same names as ExCldr. Keeping this local formatter avoids duplicate modules in
  release assembly while preserving the small `Cldr.Number.to_string!/2` surface
  the app uses today.
  """

  @doc """
  Formats a numeric value with comma group separators.

  The current report call sites pass `format: :standard` and
  `fractional_digits: 2`; the `:format` option is accepted for compatibility.
  """
  def to_string!(value, opts \\ []) do
    fractional_digits = Keyword.get(opts, :fractional_digits, 0)

    unless is_integer(fractional_digits) and fractional_digits >= 0 do
      raise ArgumentError, ":fractional_digits must be a non-negative integer"
    end

    value
    |> to_decimal!()
    |> Decimal.round(fractional_digits)
    |> Decimal.to_string(:normal)
    |> add_thousands_separator(fractional_digits)
  end

  defp to_decimal!(%Decimal{} = value), do: value
  defp to_decimal!(value) when is_integer(value), do: Decimal.new(value)
  defp to_decimal!(value) when is_float(value), do: Decimal.from_float(value)

  defp to_decimal!(value) when is_binary(value) do
    case Decimal.parse(value) do
      {decimal, ""} -> decimal
      {_decimal, _rest} -> raise ArgumentError, "expected numeric string, got: #{inspect(value)}"
      :error -> raise ArgumentError, "expected numeric string, got: #{inspect(value)}"
    end
  end

  defp to_decimal!(value), do: raise(ArgumentError, "expected number, got: #{inspect(value)}")

  defp add_thousands_separator(decimal_string, fractional_digits) do
    {sign, unsigned} =
      case decimal_string do
        "-" <> rest -> {"-", rest}
        rest -> {"", rest}
      end

    {integer_part, fractional_part} =
      case String.split(unsigned, ".", parts: 2) do
        [integer_part, fractional_part] -> {integer_part, fractional_part}
        [integer_part] -> {integer_part, ""}
      end

    grouped_integer =
      integer_part
      |> String.graphemes()
      |> Enum.reverse()
      |> Enum.chunk_every(3)
      |> Enum.map_join(",", &Enum.join/1)
      |> String.reverse()

    if fractional_digits == 0 do
      sign <> grouped_integer
    else
      fractional_part = String.pad_trailing(fractional_part, fractional_digits, "0")

      sign <> grouped_integer <> "." <> String.slice(fractional_part, 0, fractional_digits)
    end
  end
end
