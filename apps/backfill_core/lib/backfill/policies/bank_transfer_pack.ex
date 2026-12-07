# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.BankTransferPack do
  @moduledoc """
  Policy Pack to transform bank transfer documents into journal entries.

  Creates balanced journal entries for transfers between accounts:
  - Debit: To Account (receiving the funds)
  - Credit: From Account (sending the funds)

  Bank transfers are simple two-line entries that move money between
  accounts within the same business.
  """

  @behaviour Backfill.Policies.Registry

  alias Backfill.Domains.Platform
  alias Backfill.Finance.FxRates
  alias Backfill.Policies.DimensionExtractor
  alias Backfill.Policies.Error.ValidationError

  import Backfill.Policies.PackHelpers, except: [validate_canonical: 1, get_total_amount: 1]

  @impl true
  def execute(canonical_version, _config) do
    with :ok <- validate_canonical(canonical_version),
         {:ok, entry_attrs} <- build_journal_entry(canonical_version),
         {:ok, lines} <- build_journal_lines(canonical_version),
         :ok <- validate_transfer_balance(canonical_version, lines) do
      {:ok, %{entry: entry_attrs, lines: declare_valuation_basis(lines)}}
    end
  end

  defp validate_canonical(canonical_version) do
    payload = canonical_version.payload || %{}
    amount = Map.get(canonical_version, :total_amount) || Map.get(payload, "amount")
    currency = Map.get(canonical_version, :currency) || Map.get(payload, "currency")
    from_account_id = Map.get(payload, "from_account_id")
    to_account_id = Map.get(payload, "to_account_id")

    validate_base_fields(canonical_version, amount, currency, from_account_id, to_account_id)
    validate_cross_currency_fields(payload, currency)
  end

  defp validate_base_fields(
         canonical_version,
         amount,
         currency,
         from_account_id,
         to_account_id
       ) do
    cond do
      is_nil(amount) ->
        raise ValidationError,
          message: "Missing required field: amount",
          context: %{canonical_version: Map.take(canonical_version, [:id])}

      is_nil(currency) ->
        raise ValidationError,
          message: "Missing required field: currency",
          context: %{canonical_version: Map.take(canonical_version, [:id])}

      is_nil(from_account_id) ->
        raise ValidationError,
          message: "Missing required field: from_account_id",
          context: %{canonical_version: Map.take(canonical_version, [:id])}

      is_nil(to_account_id) ->
        raise ValidationError,
          message: "Missing required field: to_account_id",
          context: %{canonical_version: Map.take(canonical_version, [:id])}

      from_account_id == to_account_id ->
        raise ValidationError,
          message: "Cannot transfer to the same account",
          context: %{from_account_id: from_account_id, to_account_id: to_account_id}

      true ->
        :ok
    end
  end

  defp validate_cross_currency_fields(payload, currency) do
    cond do
      not different_currency?(payload, currency) ->
        :ok

      is_nil(Map.get(payload, "destination_amount")) ->
        raise ValidationError,
          message: "Cross-currency transfer requires destination_amount",
          context: %{
            currency: currency,
            destination_currency: Map.get(payload, "destination_currency")
          }

      is_nil(Map.get(payload, "residual_account_id")) ->
        raise ValidationError,
          message: "Cross-currency transfer requires an explicit FX or fee residual account",
          context: %{
            currency: currency,
            destination_currency: Map.get(payload, "destination_currency")
          }

      Map.get(payload, "residual_type") not in ["fx", "fee"] ->
        raise ValidationError,
          message: "Cross-currency transfer residual_type must be fx or fee",
          context: %{residual_type: Map.get(payload, "residual_type")}

      true ->
        :ok
    end
  end

  defp build_journal_entry(canonical_version) do
    entry_date = entry_date(canonical_version)

    memo = get_in(canonical_version.payload, ["memo"]) || "Bank Transfer"

    {:ok,
     %{
       entry_date: entry_date,
       memo: memo,
       status: :draft
     }}
  end

  defp build_journal_lines(canonical_version) do
    amount = get_total_amount(canonical_version)
    payload = canonical_version.payload || %{}

    destination_currency = Map.get(payload, "destination_currency") || canonical_version.currency
    destination_amount = Map.get(payload, "destination_amount") || amount

    if destination_currency == canonical_version.currency do
      {:ok, same_currency_lines(canonical_version, payload, amount)}
    else
      build_cross_currency_lines(
        canonical_version,
        payload,
        amount,
        destination_amount,
        destination_currency
      )
    end
  end

  defp same_currency_lines(canonical_version, payload, amount) do
    from_account_id = Map.get(payload, "from_account_id")
    to_account_id = Map.get(payload, "to_account_id")

    debit_line = %{
      account_id: to_account_id,
      debit_amount: amount,
      credit_amount: nil,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Transfer In",
      line_number: 1
    }

    # Credit line - money going OUT OF the from_account
    credit_line = %{
      account_id: from_account_id,
      debit_amount: nil,
      credit_amount: amount,
      source_version_id: canonical_version.id,
      source_line_id: nil,
      dimensions: build_dimensions(canonical_version),
      memo: "Transfer Out",
      line_number: 2
    }

    [debit_line, credit_line]
  end

  defp build_cross_currency_lines(
         canonical_version,
         payload,
         source_amount,
         destination_amount,
         destination_currency
       ) do
    tenant_id = canonical_version.tenant_id

    tenant = Platform.get_tenant!(tenant_id, tenant: tenant_id, authorize?: false)
    rate_date = entry_date(canonical_version)

    with {:ok, source_quote} <-
           FxRates.rate_on(
             tenant_id,
             canonical_version.currency,
             tenant.functional_currency,
             rate_date
           ),
         {:ok, destination_quote} <-
           FxRates.rate_on(
             tenant_id,
             destination_currency,
             tenant.functional_currency,
             rate_date
           ) do
      {:ok,
       [
         %{
           account_id: Map.get(payload, "to_account_id"),
           debit_amount: to_decimal!(destination_amount, "destination_amount"),
           credit_amount: nil,
           transaction_currency: destination_currency,
           valuation_quote: destination_quote,
           source_version_id: canonical_version.id,
           dimensions: build_dimensions(canonical_version),
           memo: "Cross-currency transfer in",
           line_number: 1
         },
         %{
           account_id: Map.get(payload, "from_account_id"),
           debit_amount: nil,
           credit_amount: source_amount,
           transaction_currency: canonical_version.currency,
           valuation_quote: source_quote,
           source_version_id: canonical_version.id,
           dimensions: build_dimensions(canonical_version),
           memo: "Cross-currency transfer out",
           line_number: 2
         },
         %{
           account_id: Map.get(payload, "residual_account_id"),
           debit_amount: nil,
           credit_amount: nil,
           source_version_id: canonical_version.id,
           memo: "#{Map.get(payload, "residual_type", "fx")} residual",
           dimensions: build_dimensions(canonical_version),
           metadata: %{
             residual_type: Map.get(payload, "residual_type"),
             source_to_destination_exchange_rate: Map.get(payload, "exchange_rate")
           },
           valuation_basis: :functional_residual,
           line_number: 3
         }
       ]}
    end
  end

  defp build_dimensions(canonical_version) do
    base = DimensionExtractor.build_header_line_dimensions(canonical_version, %{})

    additional =
      canonical_version.payload
      |> Map.take(["transfer_id"])
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()

    Map.merge(base, additional)
  end

  defp get_total_amount(cv), do: get_amount_only(cv)

  defp validate_transfer_balance(canonical_version, lines) do
    if different_currency?(canonical_version.payload || %{}, canonical_version.currency),
      do: :ok,
      else: validate_balance(lines)
  end

  defp different_currency?(payload, source_currency) do
    destination_currency = Map.get(payload, "destination_currency")
    destination_currency not in [nil, "", source_currency]
  end
end
