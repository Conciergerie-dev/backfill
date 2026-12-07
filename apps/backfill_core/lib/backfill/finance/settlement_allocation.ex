# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.SettlementAllocation do
  @moduledoc """
  Builds an immutable, fully valued settlement-allocation snapshot.

  The source document carrying value is relieved proportionally for intermediate
  applications and by exact remainder for the final application. Settlement cash
  is valued from the tenant rate service on the application date. The resulting
  difference is classified as realized FX according to whether AR or AP is being
  settled.
  """

  alias Backfill.Finance.{FxRateQuote, FxRates, SettlementAdjustment}
  alias Backfill.Money.Currency

  @snapshot_fields ~w(document_amount document_currency settlement_amount settlement_currency
                      original_document_amount original_functional_carrying_amount
                      historical_rate historical_rate_date historical_rate_source
                      operational_adjustments)a

  @enforce_keys [
    :allocation_key,
    :kind,
    :document_id,
    :document_amount,
    :document_currency,
    :settlement_amount,
    :settlement_currency,
    :functional_currency,
    :original_document_amount,
    :original_functional_carrying_amount,
    :previously_applied_document_amount,
    :previously_relieved_functional_amount,
    :relieved_functional_amount,
    :settlement_functional_amount,
    :historical_rate,
    :historical_rate_date,
    :historical_rate_source,
    :historical_rate_metadata,
    :settlement_quote,
    :operational_adjustments,
    :realized_fx_amount,
    :realized_fx_slot,
    :realized_fx_side,
    :final_allocation
  ]
  defstruct @enforce_keys

  @type kind :: :ar | :ap
  @type t :: %__MODULE__{}

  @spec snapshot?(map()) :: boolean()
  def snapshot?(allocation) when is_map(allocation) do
    Enum.any?(@snapshot_fields, &present?(field(allocation, &1)))
  end

  @spec build(kind(), map(), map()) :: {:ok, t()} | {:error, map()}
  def build(kind, allocation, context) when kind in [:ar, :ap] do
    with {:ok, document_id} <- required_string(allocation, context.document_id_field),
         {:ok, document_amount} <- required_decimal(allocation, :document_amount, :amount),
         {:ok, document_currency} <- required_currency(allocation, :document_currency),
         {:ok, settlement_currency} <-
           currency(allocation, :settlement_currency, context.settlement_currency),
         {:ok, settlement_amount} <-
           settlement_amount(allocation, document_amount, document_currency, settlement_currency),
         {:ok, functional_currency} <- normalize_currency(context.functional_currency),
         {:ok, operational_adjustments} <-
           SettlementAdjustment.build_many(
             field(allocation, :operational_adjustments),
             functional_currency
           ),
         {:ok, original_document_amount} <-
           required_decimal(allocation, :original_document_amount),
         {:ok, original_functional_carrying_amount} <-
           required_decimal(allocation, :original_functional_carrying_amount),
         {:ok, previously_applied_document_amount} <-
           optional_decimal(allocation, :previously_applied_document_amount),
         {:ok, previously_relieved_functional_amount} <-
           optional_decimal(allocation, :previously_relieved_functional_amount),
         {:ok, historical_rate} <- required_decimal(allocation, :historical_rate),
         {:ok, historical_rate_date} <- required_date(allocation, :historical_rate_date),
         {:ok, historical_rate_source} <- required_string(allocation, :historical_rate_source),
         :ok <- positive(document_amount, :document_amount),
         :ok <- positive(settlement_amount, :settlement_amount),
         :ok <- positive(original_document_amount, :original_document_amount),
         :ok <-
           positive(original_functional_carrying_amount, :original_functional_carrying_amount),
         :ok <- positive(historical_rate, :historical_rate),
         :ok <-
           non_negative(previously_applied_document_amount, :previously_applied_document_amount),
         :ok <-
           non_negative(
             previously_relieved_functional_amount,
             :previously_relieved_functional_amount
           ),
         final_allocation <- truthy?(field(allocation, :final_allocation)),
         :ok <-
           validate_application_totals(
             document_amount,
             original_document_amount,
             previously_applied_document_amount,
             final_allocation
           ),
         {:ok, settlement_quote} <-
           settlement_quote(
             context.tenant_id,
             settlement_currency,
             functional_currency,
             context.settlement_date
           ) do
      relieved_functional_amount =
        relieved_functional_amount(
          document_amount,
          original_document_amount,
          original_functional_carrying_amount,
          previously_relieved_functional_amount,
          functional_currency,
          final_allocation
        )

      settlement_functional_amount =
        settlement_amount
        |> Decimal.mult(settlement_quote.rate)
        |> Currency.round!(functional_currency)

      functional_position =
        kind
        |> base_functional_position(
          settlement_functional_amount,
          relieved_functional_amount
        )
        |> add_adjustments(operational_adjustments)

      {realized_fx_slot, realized_fx_side} = classify_realized_fx(functional_position)

      {:ok,
       %__MODULE__{
         allocation_key: allocation_key(allocation, context, document_id),
         kind: kind,
         document_id: document_id,
         document_amount: document_amount,
         document_currency: document_currency,
         settlement_amount: settlement_amount,
         settlement_currency: settlement_currency,
         functional_currency: functional_currency,
         original_document_amount: original_document_amount,
         original_functional_carrying_amount: original_functional_carrying_amount,
         previously_applied_document_amount: previously_applied_document_amount,
         previously_relieved_functional_amount: previously_relieved_functional_amount,
         relieved_functional_amount: relieved_functional_amount,
         settlement_functional_amount: settlement_functional_amount,
         historical_rate: historical_rate,
         historical_rate_date: historical_rate_date,
         historical_rate_source: historical_rate_source,
         historical_rate_metadata: field(allocation, :historical_rate_metadata) || %{},
         settlement_quote: settlement_quote,
         operational_adjustments: operational_adjustments,
         realized_fx_amount: Decimal.abs(functional_position),
         realized_fx_slot: realized_fx_slot,
         realized_fx_side: realized_fx_side,
         final_allocation: final_allocation
       }}
    end
  end

  @spec metadata(t()) :: map()
  def metadata(%__MODULE__{} = allocation) do
    %{
      allocation_key: allocation.allocation_key,
      kind: allocation.kind,
      document_id: allocation.document_id,
      document_amount: allocation.document_amount,
      document_currency: allocation.document_currency,
      settlement_amount: allocation.settlement_amount,
      settlement_currency: allocation.settlement_currency,
      functional_currency: allocation.functional_currency,
      original_document_amount: allocation.original_document_amount,
      original_functional_carrying_amount: allocation.original_functional_carrying_amount,
      previously_applied_document_amount: allocation.previously_applied_document_amount,
      previously_relieved_functional_amount: allocation.previously_relieved_functional_amount,
      relieved_functional_amount: allocation.relieved_functional_amount,
      settlement_functional_amount: allocation.settlement_functional_amount,
      historical_rate: allocation.historical_rate,
      historical_rate_date: allocation.historical_rate_date,
      historical_rate_source: allocation.historical_rate_source,
      historical_rate_metadata: allocation.historical_rate_metadata,
      settlement_rate: allocation.settlement_quote.rate,
      settlement_rate_date: allocation.settlement_quote.effective_date,
      settlement_rate_source: allocation.settlement_quote.source,
      settlement_rate_metadata: quote_metadata(allocation.settlement_quote),
      operational_adjustments:
        Enum.map(allocation.operational_adjustments, &SettlementAdjustment.metadata/1),
      realized_fx_amount: allocation.realized_fx_amount,
      realized_fx_slot: allocation.realized_fx_slot,
      realized_fx_side: allocation.realized_fx_side,
      final_allocation: allocation.final_allocation
    }
  end

  defp settlement_amount(allocation, document_amount, currency, currency) do
    optional_decimal(allocation, :settlement_amount, document_amount)
  end

  defp settlement_amount(allocation, _document_amount, _document_currency, _settlement_currency) do
    required_decimal(allocation, :settlement_amount)
  end

  defp relieved_functional_amount(
         _document_amount,
         _original_document_amount,
         original_functional_carrying_amount,
         previously_relieved_functional_amount,
         functional_currency,
         true
       ) do
    original_functional_carrying_amount
    |> Decimal.sub(previously_relieved_functional_amount)
    |> Currency.round!(functional_currency)
  end

  defp relieved_functional_amount(
         document_amount,
         original_document_amount,
         original_functional_carrying_amount,
         _previously_relieved_functional_amount,
         functional_currency,
         false
       ) do
    original_functional_carrying_amount
    |> Decimal.mult(document_amount)
    |> Decimal.div(original_document_amount)
    |> Currency.round!(functional_currency)
  end

  defp classify_realized_fx(functional_position) do
    if Decimal.equal?(functional_position, 0) do
      {nil, nil}
    else
      non_zero_realized_fx(functional_position)
    end
  end

  defp non_zero_realized_fx(functional_position) do
    if Decimal.positive?(functional_position),
      do: {:realized_fx_gain, :credit},
      else: {:realized_fx_loss, :debit}
  end

  defp base_functional_position(:ar, settlement, carrying), do: Decimal.sub(settlement, carrying)
  defp base_functional_position(:ap, settlement, carrying), do: Decimal.sub(carrying, settlement)

  defp add_adjustments(position, adjustments) do
    Enum.reduce(adjustments, position, fn adjustment, total ->
      Decimal.add(total, SettlementAdjustment.signed_functional_amount(adjustment))
    end)
  end

  defp validate_application_totals(amount, original, previous, final?) do
    applied = Decimal.add(previous, amount)

    cond do
      Decimal.compare(applied, original) == :gt ->
        error(:document_amount, :over_application)

      final? and not Decimal.equal?(applied, original) ->
        error(:document_amount, :final_allocation_must_settle_remaining_amount)

      true ->
        :ok
    end
  end

  defp settlement_quote(tenant_id, from_currency, to_currency, settlement_date) do
    case FxRates.rate_on(tenant_id, from_currency, to_currency, settlement_date) do
      {:ok, quote} ->
        {:ok, quote}

      {:error, reason} ->
        {:error,
         %{
           type: reason,
           settlement_currency: from_currency,
           functional_currency: to_currency,
           settlement_date: settlement_date
         }}
    end
  end

  defp allocation_key(allocation, context, document_id) do
    field(allocation, :allocation_id) ||
      "#{context.canonical_version_id}:#{context.allocation_index}:#{document_id}"
  end

  defp quote_metadata(%FxRateQuote{} = quote) do
    %{
      lookup_method: quote.lookup_method,
      requested_date: quote.requested_date,
      effective_date: quote.effective_date,
      source: quote.source,
      rate_record_ids: quote.rate_record_ids,
      metadata: quote.metadata
    }
  end

  defp required_decimal(map, key, fallback_key \\ nil) do
    value = field(map, key) || (fallback_key && field(map, fallback_key))

    case decimal(value) do
      {:ok, decimal} -> {:ok, decimal}
      :error -> error(key, :required_decimal)
    end
  end

  defp optional_decimal(map, key, default \\ Decimal.new(0)) do
    case field(map, key) do
      nil -> {:ok, default}
      value -> if match?({:ok, _}, decimal(value)), do: decimal(value), else: error(key, :decimal)
    end
  end

  defp decimal(%Decimal{} = value), do: {:ok, value}

  defp decimal(value) when is_binary(value) or is_integer(value) or is_float(value) do
    Decimal.cast(value)
  end

  defp decimal(_value), do: :error

  defp required_currency(map, key) do
    case field(map, key) do
      nil -> error(key, :required_currency)
      value -> normalize_currency(value)
    end
  end

  defp currency(map, key, default), do: normalize_currency(field(map, key) || default)

  defp normalize_currency(value) do
    case Currency.normalize_code(value) do
      {:ok, currency} -> {:ok, currency}
      {:error, _error} -> error(:currency, :invalid_currency)
    end
  end

  defp required_date(map, key) do
    case field(map, key) do
      %Date{} = date -> {:ok, date}
      value when is_binary(value) -> Date.from_iso8601(value)
      _value -> error(key, :required_date)
    end
  end

  defp required_string(map, key) do
    case field(map, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _value -> error(key, :required_string)
    end
  end

  defp positive(value, field) do
    if Decimal.positive?(value), do: :ok, else: error(field, :must_be_positive)
  end

  defp non_negative(value, field) do
    if Decimal.negative?(value), do: error(field, :must_be_non_negative), else: :ok
  end

  defp truthy?(value), do: value in [true, "true", 1, "1"]

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?([]), do: false
  defp present?(_value), do: true

  defp field(map, key), do: Map.get(map, key) || Map.get(map, to_string(key))

  defp error(field, reason),
    do: {:error, %{type: :invalid_settlement_allocation, field: field, reason: reason}}
end
