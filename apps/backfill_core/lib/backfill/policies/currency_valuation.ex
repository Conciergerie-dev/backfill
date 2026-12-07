# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.CurrencyValuation do
  @moduledoc """
  Values policy output into immutable transaction- and functional-currency snapshots.

  Policy packs declare valuation intent; this module owns rate lookup, ISO rounding,
  compatibility dual-writes, and the final functional balance check.
  """

  alias Backfill.Finance.{FxRateQuote, FxRates}
  alias Backfill.Money.Currency

  @schema_version 1

  @type valuation_error ::
          %{required(:type) => atom(), optional(atom()) => term()}

  @spec value(Ash.Resource.record(), Ash.Resource.record(), map(), [map()]) ::
          {:ok, %{entry: map(), lines: [map()]}} | {:error, valuation_error()}
  def value(tenant, canonical_version, entry_attrs, line_attrs) do
    value_with_rate_source(tenant, canonical_version, entry_attrs, line_attrs, :live)
  end

  @doc "Values policy output using only the exchange rates captured in a manifest."
  @spec value_from_snapshot(map(), map(), map(), [map()], [map()]) ::
          {:ok, %{entry: map(), lines: [map()]}} | {:error, valuation_error()}
  def value_from_snapshot(tenant, canonical_version, entry_attrs, line_attrs, exchange_rates) do
    value_with_rate_source(
      tenant,
      canonical_version,
      entry_attrs,
      line_attrs,
      {:snapshot, exchange_rates}
    )
  end

  defp value_with_rate_source(tenant, canonical_version, entry_attrs, line_attrs, rate_source) do
    with {:ok, transaction_currency} <- normalize_currency(canonical_version.currency, :currency),
         {:ok, functional_currency} <-
           normalize_currency(tenant.functional_currency, :functional_currency),
         :ok <-
           allow_posting(tenant.currency_capability, transaction_currency, functional_currency),
         rate_date <- rate_date(canonical_version, entry_attrs),
         {:ok, quote} <-
           resolve_quote_for_lines(
             line_attrs,
             tenant.id,
             transaction_currency,
             functional_currency,
             rate_date,
             rate_source
           ),
         {:ok, lines} <-
           value_lines(line_attrs, transaction_currency, functional_currency, quote),
         :ok <-
           allow_line_posting(tenant.currency_capability, lines, functional_currency),
         :ok <- validate_functional_balance(lines) do
      conversion_status =
        if Enum.all?(lines, &(&1.transaction_currency == functional_currency)),
          do: :not_required,
          else: :complete

      entry =
        Map.merge(entry_attrs, %{
          currency: transaction_currency,
          functional_currency: functional_currency,
          primary_transaction_currency: transaction_currency,
          rate_date: rate_date,
          rate_provenance:
            if(quote, do: quote_metadata(quote), else: Map.get(entry_attrs, :rate_provenance)),
          currency_schema_version: @schema_version,
          currency_conversion_status: conversion_status
        })

      {:ok, %{entry: entry, lines: lines}}
    end
  end

  defp normalize_currency(value, field) do
    case Currency.normalize_code(value) do
      {:ok, code} ->
        {:ok, code}

      {:error, error} ->
        {:error, %{type: :invalid_currency, field: field, message: error.message}}
    end
  end

  defp allow_posting(_capability, currency, currency), do: :ok

  defp allow_posting(capability, _transaction_currency, _functional_currency)
       when capability in [:foreign_posting, :multi_currency],
       do: :ok

  defp allow_posting(_capability, transaction_currency, functional_currency) do
    {:error,
     %{
       type: :foreign_posting_disabled,
       transaction_currency: transaction_currency,
       functional_currency: functional_currency
     }}
  end

  defp allow_line_posting(capability, lines, functional_currency) do
    Enum.reduce_while(lines, :ok, fn line, :ok ->
      transaction_currency = Map.get(line, :transaction_currency)

      case allow_posting(capability, transaction_currency, functional_currency) do
        :ok ->
          {:cont, :ok}

        {:error, reason} ->
          {:halt,
           {:error,
            reason
            |> Map.put(:line_number, Map.get(line, :line_number))
            |> Map.put(:account_id, Map.get(line, :account_id))}}
      end
    end)
  end

  defp rate_date(canonical_version, entry_attrs) do
    Map.get(entry_attrs, :rate_date) || canonical_version.effective_date ||
      canonical_version.document_date || Map.fetch!(entry_attrs, :entry_date)
  end

  defp resolve_quote(tenant_id, transaction_currency, functional_currency, rate_date) do
    case FxRates.rate_on(
           tenant_id,
           transaction_currency,
           functional_currency,
           rate_date
         ) do
      {:ok, quote} ->
        {:ok, quote}

      {:error, reason} ->
        {:error,
         %{
           type: reason,
           transaction_currency: transaction_currency,
           functional_currency: functional_currency,
           rate_date: rate_date
         }}
    end
  end

  defp resolve_quote_for_lines(
         lines,
         tenant_id,
         transaction_currency,
         functional_currency,
         rate_date,
         rate_source
       ) do
    quoted_lines = Enum.filter(lines, &Map.has_key?(&1, :valuation_quote))

    cond do
      quoted_lines != [] ->
        validate_line_quotes(quoted_lines, functional_currency, rate_date)

      Enum.any?(lines, &(Map.get(&1, :valuation_basis) == :current)) ->
        resolve_quote(
          rate_source,
          tenant_id,
          transaction_currency,
          functional_currency,
          rate_date
        )

      true ->
        {:ok, nil}
    end
  end

  defp resolve_quote(
         {:snapshot, rates},
         tenant_id,
         transaction_currency,
         functional_currency,
         rate_date
       ) do
    case FxRates.rate_from_snapshot(
           rates,
           transaction_currency,
           functional_currency,
           rate_date,
           tenant_id: tenant_id
         ) do
      {:ok, quote} ->
        {:ok, quote}

      {:error, reason} ->
        {:error,
         %{
           type: reason,
           transaction_currency: transaction_currency,
           functional_currency: functional_currency,
           rate_date: rate_date
         }}
    end
  end

  defp resolve_quote(
         :live,
         tenant_id,
         transaction_currency,
         functional_currency,
         rate_date
       ) do
    resolve_quote(tenant_id, transaction_currency, functional_currency, rate_date)
  end

  defp validate_line_quotes([first | rest], functional_currency, rate_date) do
    quote = Map.get(first, :valuation_quote)

    valid? =
      valid_line_quote?(first, functional_currency, rate_date) and
        Enum.all?(rest, &valid_line_quote?(&1, functional_currency, rate_date))

    if valid?,
      do: {:ok, quote},
      else: {:error, %{type: :inconsistent_server_valuation_quotes}}
  end

  defp validate_line_quotes(_lines, _functional_currency, _rate_date),
    do: {:error, %{type: :invalid_server_valuation_quote}}

  defp valid_line_quote?(line, functional_currency, rate_date) do
    case Map.get(line, :valuation_quote) do
      %FxRateQuote{} = quote ->
        quote.from_currency == Map.get(line, :transaction_currency) and
          quote.to_currency == functional_currency and quote.requested_date == rate_date

      _quote ->
        false
    end
  end

  defp value_lines(lines, transaction_currency, functional_currency, quote) do
    {residual_lines, operational_lines} =
      Enum.split_with(lines, &(Map.get(&1, :valuation_basis) == :functional_residual))

    with :ok <- validate_residual_groups(residual_lines),
         {:ok, valued_lines} <-
           value_operational_lines(
             operational_lines,
             transaction_currency,
             functional_currency,
             quote
           ) do
      value_residual_lines(residual_lines, valued_lines, functional_currency)
    end
  end

  defp validate_residual_groups(residual_lines) when length(residual_lines) <= 1, do: :ok

  defp validate_residual_groups(residual_lines) do
    keys = Enum.map(residual_lines, &allocation_key/1)

    if Enum.all?(keys, &is_binary/1) and Enum.uniq(keys) == keys do
      :ok
    else
      {:error, %{type: :ambiguous_functional_residual_lines, count: length(residual_lines)}}
    end
  end

  defp value_operational_lines(lines, transaction_currency, functional_currency, quote) do
    Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, valued_lines} ->
      case value_line(line, transaction_currency, functional_currency, quote) do
        {:ok, valued_line} -> {:cont, {:ok, [valued_line | valued_lines]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, valued_lines} -> {:ok, Enum.reverse(valued_lines)}
      {:error, reason} -> {:error, reason}
    end
  end

  defp value_line(line, transaction_currency, functional_currency, quote) do
    valuation_basis = Map.get(line, :valuation_basis)

    case valuation_basis do
      :current ->
        value_current_line(line, transaction_currency, functional_currency, quote)

      basis when basis in [:historical, :closing] ->
        value_snapshot_line(line, functional_currency, basis)

      _other ->
        {:error, %{type: :unsupported_valuation_basis, valuation_basis: valuation_basis}}
    end
  end

  defp value_current_line(line, transaction_currency, functional_currency, quote) do
    line_quote = Map.get(line, :valuation_quote) || quote
    line_transaction_currency = Map.get(line, :transaction_currency) || transaction_currency

    if match?(%FxRateQuote{}, line_quote) and
         line_quote.from_currency == line_transaction_currency and
         line_quote.to_currency == functional_currency do
      transaction_debit = Map.get(line, :transaction_debit_amount) || Map.get(line, :debit_amount)

      transaction_credit =
        Map.get(line, :transaction_credit_amount) || Map.get(line, :credit_amount)

      {:ok,
       line
       |> Map.delete(:valuation_quote)
       |> Map.merge(%{
         transaction_currency: line_transaction_currency,
         transaction_debit_amount: transaction_debit,
         transaction_credit_amount: transaction_credit,
         functional_currency: functional_currency,
         functional_debit_amount:
           convert(transaction_debit, line_quote.rate, functional_currency),
         functional_credit_amount:
           convert(transaction_credit, line_quote.rate, functional_currency),
         exchange_rate: line_quote.rate,
         exchange_rate_date: line_quote.effective_date,
         exchange_rate_source: line_quote.source,
         exchange_rate_metadata: quote_metadata(line_quote),
         valuation_basis: :current
       })}
    else
      {:error,
       %{
         type: :missing_current_valuation_quote,
         transaction_currency: line_transaction_currency,
         functional_currency: functional_currency,
         line_number: Map.get(line, :line_number)
       }}
    end
  end

  defp value_snapshot_line(line, functional_currency, valuation_basis) do
    required = [
      :transaction_currency,
      :exchange_rate,
      :exchange_rate_date,
      :exchange_rate_source
    ]

    missing = Enum.filter(required, &(Map.get(line, &1) in [nil, ""]))

    functional_amount =
      Map.get(line, :functional_debit_amount) || Map.get(line, :functional_credit_amount)

    if missing == [] and not is_nil(functional_amount) do
      {:ok,
       line
       |> Map.delete(:valuation_quote)
       |> Map.put(:functional_currency, functional_currency)
       |> Map.put(:valuation_basis, valuation_basis)}
    else
      {:error,
       %{
         type: :incomplete_valuation_snapshot,
         valuation_basis: valuation_basis,
         missing_fields: missing,
         missing_functional_amount: is_nil(functional_amount)
       }}
    end
  end

  defp convert(nil, _rate, _currency), do: nil
  defp convert(amount, rate, currency), do: Currency.round!(Decimal.mult(amount, rate), currency)

  defp value_residual_lines([], valued_lines, _functional_currency), do: {:ok, valued_lines}

  defp value_residual_lines(residual_lines, valued_lines, functional_currency) do
    residuals =
      Enum.map(residual_lines, fn residual ->
        key = allocation_key(residual)

        scoped_lines =
          if key do
            Enum.filter(valued_lines, &(allocation_key(&1) == key))
          else
            valued_lines
          end

        value_residual_line(residual, scoped_lines, functional_currency)
      end)
      |> Enum.reject(&is_nil/1)

    {:ok, Enum.sort_by(valued_lines ++ residuals, &Map.get(&1, :line_number, 0))}
  end

  defp value_residual_line(line, valued_lines, functional_currency) do
    debit_total = sum(valued_lines, :functional_debit_amount)
    credit_total = sum(valued_lines, :functional_credit_amount)

    {debit, credit} =
      case Decimal.compare(debit_total, credit_total) do
        :gt -> {nil, Decimal.sub(debit_total, credit_total)}
        :lt -> {Decimal.sub(credit_total, debit_total), nil}
        :eq -> {nil, nil}
      end

    if is_nil(debit) and is_nil(credit) do
      nil
    else
      residual_account_id = residual_account_id(line, debit, credit)

      metadata =
        line
        |> Map.get(:metadata, %{})
        |> Map.put(:derived_functional_debit_amount, debit)
        |> Map.put(:derived_functional_credit_amount, credit)

      Map.merge(line, %{
        account_id: residual_account_id,
        debit_amount: debit,
        credit_amount: credit,
        transaction_currency: functional_currency,
        transaction_debit_amount: debit,
        transaction_credit_amount: credit,
        functional_currency: functional_currency,
        functional_debit_amount: debit,
        functional_credit_amount: credit,
        exchange_rate: Decimal.new(1),
        exchange_rate_date: nil,
        exchange_rate_source: "not_required",
        exchange_rate_metadata: %{lookup_method: :functional_residual},
        metadata: metadata,
        valuation_basis: :functional_residual
      })
    end
  end

  defp residual_account_id(line, debit, credit) do
    accounts =
      line
      |> Map.get(:metadata, %{})
      |> then(
        &(Map.get(&1, :functional_residual_accounts) ||
            Map.get(&1, "functional_residual_accounts") || %{})
      )

    cond do
      debit ->
        Map.get(accounts, :debit) || Map.get(accounts, "debit") || Map.get(line, :account_id)

      credit ->
        Map.get(accounts, :credit) || Map.get(accounts, "credit") || Map.get(line, :account_id)
    end
  end

  defp allocation_key(line) do
    line
    |> Map.get(:metadata, %{})
    |> then(
      &(Map.get(&1, :settlement_allocation_key) || Map.get(&1, "settlement_allocation_key"))
    )
  end

  defp validate_functional_balance(lines) do
    debit = sum(lines, :functional_debit_amount)
    credit = sum(lines, :functional_credit_amount)

    if Decimal.equal?(debit, credit) do
      :ok
    else
      {:error,
       %{
         type: :functional_balance_mismatch,
         functional_debits: Decimal.to_string(debit),
         functional_credits: Decimal.to_string(credit)
       }}
    end
  end

  defp sum(lines, field) do
    Enum.reduce(lines, Decimal.new(0), fn line, total ->
      Decimal.add(total, Map.get(line, field) || Decimal.new(0))
    end)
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
end
