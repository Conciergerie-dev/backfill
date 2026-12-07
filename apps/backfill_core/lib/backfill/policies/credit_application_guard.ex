# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.CreditApplicationGuard do
  @moduledoc """
  Defines the supported currency boundary for credits and refunds.

  Unapplied credits have no target document and are allowed. Applications and
  refunds in the same currency as the target are allowed. Cross-currency use is
  rejected explicitly until it is routed through a typed settlement workflow
  carrying both monetary amounts and historical economics.
  """

  alias Backfill.Money.Currency

  @spec validate(Ash.Resource.record(), String.t(), String.t()) :: :ok | {:error, map()}
  def validate(canonical_version, target_id_field, target_currency_field) do
    payload = canonical_version.payload || %{}
    target_id = payload[target_id_field]

    if target_id in [nil, ""] do
      :ok
    else
      case payload[target_currency_field] do
        currency when is_binary(currency) and currency != "" ->
          validate_application_currency(
            canonical_version.currency,
            currency,
            target_id,
            target_id_field
          )

        _currency ->
          {:error,
           %{
             type: :applied_document_currency_required,
             field: target_currency_field,
             target_id: target_id,
             target_type: target_id_field
           }}
      end
    end
  end

  defp validate_application_currency(source_currency, target_currency, target_id, target_type) do
    with {:ok, source} <- normalize(source_currency, :source_currency),
         {:ok, target} <- normalize(target_currency, :target_currency) do
      if source == target do
        :ok
      else
        {:error,
         %{
           type: :cross_currency_credit_application_requires_settlement_workflow,
           source_currency: source,
           target_currency: target,
           target_id: target_id,
           target_type: target_type
         }}
      end
    end
  end

  defp normalize(value, field) do
    case Currency.normalize_code(value) do
      {:ok, currency} -> {:ok, currency}
      {:error, reason} -> {:error, %{type: :invalid_currency, field: field, reason: reason}}
    end
  end
end
