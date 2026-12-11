# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vat.Estimate.Summary do
  @moduledoc """
  Fork: sums the VAT of a period's documents into a cash estimate, never a VAT return. Purchases
  follow the company's deduction setting like the posting packs do; what cannot be summed is
  counted in `not_covered`.
  """

  alias Backfill.Vat.Deduction

  @sales ~w(invoice sales_receipt credit_memo)
  @credits ~w(credit_memo vendor_credit)

  @type doc :: %{document_type: String.t(), currency: String.t() | nil, payload: map()}

  @spec summarize([doc()], map() | nil, String.t()) :: map()
  def summarize(documents, vat_settings, functional_currency) do
    setting = Deduction.setting(vat_settings)

    initial = %{
      currency: functional_currency,
      collected: Decimal.new(0),
      deductible: Decimal.new(0),
      documents: 0,
      drafts: 0,
      not_covered: %{unknown_vat: 0, reverse_charge: 0, deduction_unset: 0, other_currency: 0}
    }

    documents
    |> Enum.reduce(initial, &add(&1, &2, setting, functional_currency))
    |> then(&Map.put(&1, :estimate, Decimal.sub(&1.collected, &1.deductible)))
  end

  defp add(%{currency: currency}, report, _setting, functional) when currency != functional,
    do: count(report, :other_currency)

  defp add(doc, report, setting, _functional) do
    payload = doc.payload || %{}
    report = %{report | documents: report.documents + 1}
    report = if draft?(payload), do: %{report | drafts: report.drafts + 1}, else: report
    sign = if doc.document_type in @credits, do: Decimal.new(-1), else: Decimal.new(1)

    case tax_amounts(payload) do
      [] -> without_tax_lines(report, doc.document_type, payload)
      amounts -> with_tax_lines(report, doc.document_type, payload, amounts, sign, setting)
    end
  end

  defp with_tax_lines(report, type, _payload, amounts, sign, _setting) when type in @sales,
    do: %{report | collected: Decimal.add(report.collected, signed_sum(amounts, sign))}

  defp with_tax_lines(report, _type, payload, amounts, sign, setting) do
    allocation = get_in(payload, ["metadata", "vat_allocation"])

    case Deduction.rate(setting, allocation) do
      {:ok, rate} ->
        currency = report.currency

        deductible =
          amounts
          |> Enum.map(fn amount -> amount |> Deduction.split(rate, currency) |> elem(0) end)
          |> signed_sum(sign)

        %{report | deductible: Decimal.add(report.deductible, deductible)}

      {:error, :vat_deduction_unset} ->
        count(report, :deduction_unset)
    end
  end

  defp without_tax_lines(report, type, payload) when type not in @sales do
    case get_in(payload, ["metadata", "vat_mention"]) do
      "reverse_charge" -> count(report, :reverse_charge)
      mention when mention in ["not_applicable_293b", "exempt"] -> report
      _unknown -> count(report, :unknown_vat)
    end
  end

  defp without_tax_lines(report, _sale, _payload), do: count(report, :unknown_vat)

  defp count(report, key),
    do: %{report | not_covered: Map.update!(report.not_covered, key, &(&1 + 1))}

  defp signed_sum(amounts, sign),
    do: amounts |> Enum.reduce(Decimal.new(0), &Decimal.add/2) |> Decimal.mult(sign)

  defp tax_amounts(payload) do
    payload
    |> Map.get("lines", [])
    |> Enum.filter(&(is_map(&1) and to_string(&1["line_type"]) == "tax"))
    |> Enum.map(&decimal(&1["amount"]))
    |> Enum.reject(&Decimal.equal?(&1, 0))
  end

  defp decimal(%Decimal{} = value), do: value

  defp decimal(value) when is_binary(value) or is_integer(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> decimal
      :error -> Decimal.new(0)
    end
  end

  defp decimal(value) when is_float(value), do: Decimal.from_float(value)
  defp decimal(_value), do: Decimal.new(0)

  defp draft?(payload),
    do:
      to_string(payload["approval_status"]) == "draft" or to_string(payload["status"]) == "draft"
end
