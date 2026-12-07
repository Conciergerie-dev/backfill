# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InvoicePayHTML do
  @moduledoc """
  Template module for hosted invoice payment pages.
  """
  use BackfillWeb, :html

  embed_templates("invoice_pay_html/*")

  # ============================================================================
  # Helpers
  # ============================================================================

  def format_currency(nil, _currency), do: "-"

  def format_currency(amount, currency) do
    symbol = currency_symbol(currency)
    formatted = format_decimal(amount)
    "#{symbol}#{formatted}"
  end

  def format_date(nil), do: "-"
  def format_date(%Date{} = d), do: Calendar.strftime(d, "%B %d, %Y")
  def format_date(%DateTime{} = dt), do: Calendar.strftime(dt, "%B %d, %Y")
  def format_date(%NaiveDateTime{} = dt), do: Calendar.strftime(dt, "%B %d, %Y")
  def format_date(_), do: "-"

  defp currency_symbol(nil), do: "$"

  defp currency_symbol(currency) do
    case String.upcase(to_string(currency)) do
      "USD" -> "$"
      "EUR" -> "\u20AC"
      "GBP" -> "\u00A3"
      "CAD" -> "CA$"
      "AUD" -> "A$"
      "JPY" -> "\u00A5"
      _ -> ""
    end
  end

  defp format_decimal(%Decimal{} = d) do
    d
    |> Decimal.round(2)
    |> Decimal.to_string(:normal)
    |> add_thousands_separator()
  end

  defp format_decimal(n) when is_number(n) do
    n
    |> Decimal.new()
    |> format_decimal()
  end

  defp format_decimal(_), do: "0.00"

  def parse_line_amount(nil), do: nil
  def parse_line_amount(%Decimal{} = d), do: d
  def parse_line_amount(n) when is_number(n), do: Decimal.new("#{n}")
  def parse_line_amount(s) when is_binary(s), do: Decimal.new(s)
  def parse_line_amount(_), do: nil

  def invoice_product_name(invoice) do
    if invoice.document_number && invoice.document_number != "" do
      "Invoice #{invoice.document_number}"
    else
      "Invoice"
    end
  end

  defp add_thousands_separator(str) do
    case String.split(str, ".") do
      [int_part, dec_part] ->
        formatted_int =
          int_part
          |> String.graphemes()
          |> Enum.reverse()
          |> Enum.chunk_every(3)
          |> Enum.join(",")
          |> String.reverse()

        "#{formatted_int}.#{dec_part}"

      [int_part] ->
        int_part
    end
  end
end
