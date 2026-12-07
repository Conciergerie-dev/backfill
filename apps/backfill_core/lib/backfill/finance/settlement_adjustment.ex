# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.SettlementAdjustment do
  @moduledoc """
  A non-FX difference applied as part of a settlement.

  Adjustments require an explicit UUID account and a complete functional snapshot,
  preventing fees, discounts, write-offs, refunds, or overpayments from being
  silently absorbed by a realized-FX residual.
  """

  alias Backfill.Money.Currency

  @types ~w(fee discount write_off refund overpayment)a
  @sides ~w(debit credit)a

  @enforce_keys [
    :type,
    :account_id,
    :side,
    :transaction_amount,
    :transaction_currency,
    :functional_amount,
    :functional_currency,
    :exchange_rate,
    :exchange_rate_date,
    :exchange_rate_source,
    :exchange_rate_metadata
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{}

  @spec build_many(term(), String.t()) :: {:ok, [t()]} | {:error, map()}
  def build_many(nil, _functional_currency), do: {:ok, []}

  def build_many(adjustments, functional_currency) when is_list(adjustments) do
    adjustments
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {adjustment, index}, {:ok, built} ->
      case build(adjustment, functional_currency) do
        {:ok, value} -> {:cont, {:ok, built ++ [value]}}
        {:error, reason} -> {:halt, {:error, Map.put(reason, :adjustment_index, index)}}
      end
    end)
  end

  def build_many(_adjustments, _functional_currency),
    do: error(:operational_adjustments, :must_be_a_list)

  @spec metadata(t()) :: map()
  def metadata(%__MODULE__{} = adjustment), do: Map.from_struct(adjustment)

  @spec signed_functional_amount(t()) :: Decimal.t()
  def signed_functional_amount(%__MODULE__{side: :debit, functional_amount: amount}), do: amount

  def signed_functional_amount(%__MODULE__{side: :credit, functional_amount: amount}),
    do: Decimal.negate(amount)

  defp build(adjustment, functional_currency) when is_map(adjustment) do
    with {:ok, type} <- enum(adjustment, :type, @types),
         {:ok, account_id} <- account_id(adjustment),
         {:ok, side} <- enum(adjustment, :side, @sides),
         {:ok, transaction_amount} <- decimal(adjustment, :transaction_amount),
         {:ok, transaction_currency} <- currency(adjustment, :transaction_currency),
         {:ok, functional_amount} <- decimal(adjustment, :functional_amount),
         {:ok, normalized_functional_currency} <- Currency.normalize_code(functional_currency),
         {:ok, exchange_rate} <- decimal(adjustment, :exchange_rate),
         {:ok, exchange_rate_date} <- date(adjustment, :exchange_rate_date),
         {:ok, exchange_rate_source} <- string(adjustment, :exchange_rate_source),
         :ok <- positive(transaction_amount, :transaction_amount),
         :ok <- positive(functional_amount, :functional_amount),
         :ok <- positive(exchange_rate, :exchange_rate) do
      {:ok,
       %__MODULE__{
         type: type,
         account_id: account_id,
         side: side,
         transaction_amount: transaction_amount,
         transaction_currency: transaction_currency,
         functional_amount: functional_amount,
         functional_currency: normalized_functional_currency,
         exchange_rate: exchange_rate,
         exchange_rate_date: exchange_rate_date,
         exchange_rate_source: exchange_rate_source,
         exchange_rate_metadata: field(adjustment, :exchange_rate_metadata) || %{}
       }}
    else
      {:error, %Ash.Error.Invalid{} = reason} ->
        {:error,
         %{type: :invalid_settlement_adjustment, field: :functional_currency, reason: reason}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp build(_adjustment, _functional_currency), do: error(:adjustment, :must_be_a_map)

  defp enum(map, key, allowed) do
    value = field(map, key)
    normalized = if is_binary(value), do: String.to_existing_atom(value), else: value

    if normalized in allowed, do: {:ok, normalized}, else: error(key, :unsupported_value)
  rescue
    ArgumentError -> error(key, :unsupported_value)
  end

  defp account_id(map) do
    case field(map, :account_id) do
      value when is_binary(value) ->
        case Ecto.UUID.cast(value) do
          {:ok, uuid} -> {:ok, uuid}
          :error -> error(:account_id, :invalid_uuid)
        end

      _value ->
        error(:account_id, :required_uuid)
    end
  end

  defp decimal(map, key) do
    case Decimal.cast(field(map, key)) do
      {:ok, value} -> {:ok, value}
      :error -> error(key, :required_decimal)
    end
  end

  defp currency(map, key) do
    case Currency.normalize_code(field(map, key)) do
      {:ok, value} -> {:ok, value}
      {:error, _reason} -> error(key, :invalid_currency)
    end
  end

  defp date(map, key) do
    case field(map, key) do
      %Date{} = value -> {:ok, value}
      value when is_binary(value) -> parse_date(value, key)
      _value -> error(key, :required_date)
    end
  end

  defp parse_date(value, key) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      {:error, _reason} -> error(key, :invalid_date)
    end
  end

  defp string(map, key) do
    case field(map, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _value -> error(key, :required_string)
    end
  end

  defp positive(value, field) do
    if Decimal.positive?(value), do: :ok, else: error(field, :must_be_positive)
  end

  defp field(map, key), do: Map.get(map, key) || Map.get(map, to_string(key))

  defp error(field, reason),
    do: {:error, %{type: :invalid_settlement_adjustment, field: field, reason: reason}}
end
