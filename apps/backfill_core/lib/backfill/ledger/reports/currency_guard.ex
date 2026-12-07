# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.CurrencyGuard do
  @moduledoc "Fail-closed guard for reports that aggregate native document amounts."

  alias Backfill.Domains.Platform
  alias Backfill.Ledger.Reports.UnsupportedCurrencyError
  alias Backfill.Money.Currency

  @spec functional_currency!(Ecto.UUID.t()) :: String.t()
  def functional_currency!(tenant_id) do
    tenant_id
    |> Platform.get_tenant!(tenant: tenant_id, authorize?: false)
    |> Map.fetch!(:functional_currency)
    |> Currency.normalize_code!()
  end

  @spec ensure_functional!(Ecto.UUID.t(), [term()], String.t()) :: String.t()
  def ensure_functional!(tenant_id, currencies, report) do
    ensure_only!(functional_currency!(tenant_id), currencies, report)
  end

  @spec ensure_only!(term(), [term()], String.t()) :: String.t()
  def ensure_only!(expected_currency, currencies, report) do
    expected_currency = Currency.normalize_code!(expected_currency)

    unsupported =
      currencies
      |> Enum.map(&normalize_for_comparison/1)
      |> Enum.reject(&(&1 == expected_currency))
      |> Enum.uniq()
      |> Enum.sort()

    if unsupported == [] do
      expected_currency
    else
      Backfill.Telemetry.currency_event(:mixed_aggregation_prevented, %{
        report: report,
        expected_currency: expected_currency,
        currencies: unsupported
      })

      raise UnsupportedCurrencyError,
        report: report,
        expected_currency: expected_currency,
        currencies: unsupported
    end
  end

  defp normalize_for_comparison(currency) do
    case Currency.normalize_code(currency) do
      {:ok, code} -> code
      {:error, _error} -> "missing or invalid currency"
    end
  end
end
