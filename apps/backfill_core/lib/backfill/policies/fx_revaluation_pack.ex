# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.FxRevaluationPack do
  @moduledoc "Policy pack for a single period-end foreign monetary exposure."

  @behaviour Backfill.Policies.Registry

  import Backfill.Policies.PackHelpers, only: [declare_valuation_basis: 1, validate_canonical: 1]

  @impl true
  def execute(canonical_version, config) do
    with :ok <- validate_canonical(canonical_version),
         {:ok, attrs} <- payload_attrs(canonical_version),
         {:ok, fx_account_id} <- fx_account_id(config, attrs.adjustment_amount),
         {:ok, lines} <- build_lines(canonical_version, attrs, fx_account_id) do
      {:ok, %{entry: build_entry(attrs), lines: declare_valuation_basis(lines)}}
    end
  end

  defp payload_attrs(canonical_version) do
    payload = canonical_version.payload || %{}

    attrs = %{
      period_end: parse_date(payload["period_end"]),
      account_id: payload["account_id"],
      exposure_reference: payload["exposure_reference"],
      transaction_currency: payload["transaction_currency"],
      functional_currency: payload["functional_currency"],
      adjustment_amount: parse_decimal(payload["adjustment_amount"]),
      closing_rate: parse_decimal(payload["closing_rate"]),
      closing_rate_date: parse_date(payload["closing_rate_date"]),
      closing_rate_source: payload["closing_rate_source"],
      closing_rate_metadata: payload["closing_rate_metadata"] || %{}
    }

    missing =
      attrs
      |> Enum.filter(fn {_key, value} -> value in [nil, ""] end)
      |> Enum.map(&elem(&1, 0))

    if missing == [],
      do: {:ok, attrs},
      else: {:error, %{type: :invalid_fx_revaluation_payload, missing_fields: missing}}
  end

  defp fx_account_id(config, adjustment_amount) do
    slot =
      if Decimal.positive?(adjustment_amount),
        do: "unrealized_fx_gain",
        else: "unrealized_fx_loss"

    case get_in(config, [:account_map, slot, :id]) do
      id when is_binary(id) and id != "" -> {:ok, id}
      _id -> {:error, %{type: :missing_account_slot, slot: slot}}
    end
  end

  defp build_entry(attrs) do
    %{
      entry_date: attrs.period_end,
      document_date: attrs.period_end,
      effective_date: attrs.period_end,
      rate_date: attrs.period_end,
      rate_provenance: attrs.closing_rate_metadata,
      memo: "Foreign currency revaluation #{attrs.exposure_reference}",
      status: :draft
    }
  end

  defp build_lines(canonical_version, attrs, fx_account_id) do
    amount = Decimal.abs(attrs.adjustment_amount)
    account_side = if Decimal.positive?(attrs.adjustment_amount), do: :debit, else: :credit
    fx_side = if account_side == :debit, do: :credit, else: :debit

    metadata = %{
      fx_revaluation: %{
        exposure_reference: attrs.exposure_reference,
        period_end: attrs.period_end,
        adjustment_amount: attrs.adjustment_amount
      }
    }

    exposure_line =
      %{
        account_id: attrs.account_id,
        transaction_currency: attrs.transaction_currency,
        functional_currency: attrs.functional_currency,
        exchange_rate: attrs.closing_rate,
        exchange_rate_date: attrs.closing_rate_date,
        exchange_rate_source: attrs.closing_rate_source,
        exchange_rate_metadata: attrs.closing_rate_metadata,
        valuation_basis: :closing,
        source_version_id: canonical_version.id,
        source_line_id: attrs.exposure_reference,
        dimensions: %{"exposure_reference" => attrs.exposure_reference},
        metadata: metadata,
        memo: "Remeasure foreign monetary balance",
        line_number: 1
      }
      |> put_functional_side(account_side, amount)

    fx_line =
      %{
        account_id: fx_account_id,
        transaction_currency: attrs.functional_currency,
        functional_currency: attrs.functional_currency,
        valuation_basis: :functional_residual,
        source_version_id: canonical_version.id,
        source_line_id: attrs.exposure_reference,
        dimensions: %{"exposure_reference" => attrs.exposure_reference},
        metadata: metadata,
        memo: "Unrealized Foreign Exchange",
        line_number: 2
      }
      |> put_transaction_side(fx_side, amount)

    {:ok, [exposure_line, fx_line]}
  end

  defp put_functional_side(line, :debit, amount) do
    Map.merge(line, %{debit_amount: amount, functional_debit_amount: amount})
  end

  defp put_functional_side(line, :credit, amount) do
    Map.merge(line, %{credit_amount: amount, functional_credit_amount: amount})
  end

  defp put_transaction_side(line, :debit, amount), do: Map.put(line, :debit_amount, amount)
  defp put_transaction_side(line, :credit, amount), do: Map.put(line, :credit_amount, amount)

  defp parse_decimal(%Decimal{} = value), do: value

  defp parse_decimal(value) do
    case Decimal.cast(value) do
      {:ok, decimal} -> decimal
      :error -> nil
    end
  end

  defp parse_date(%Date{} = value), do: value

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> date
      {:error, _reason} -> nil
    end
  end

  defp parse_date(_value), do: nil
end
