# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorCurrencyCapabilitiesTest do
  use ExUnit.Case, async: true

  alias Backfill.Platform.ConnectorCurrencyCapabilities

  @manifest %{
    "currencyCapabilities" => %{
      "currencies" => %{"mode" => "allowlist", "values" => ["USD", "EUR", "JPY", "KWD"]},
      "amountUnit" => "major",
      "taxInclusivity" => "source",
      "settlementCurrency" => "preserved",
      "fxRates" => "partial",
      "countryRestrictions" => %{"mode" => "provider"}
    }
  }

  test "validates the closed manifest shape and ISO currency allowlist" do
    assert :ok = ConnectorCurrencyCapabilities.validate_manifest(@manifest)

    assert {:error, message} =
             ConnectorCurrencyCapabilities.validate_manifest(
               put_in(@manifest, ["currencyCapabilities", "currencies", "values"], ["usd"])
             )

    assert message =~ "uppercase ISO 4217"
  end

  test "rejects unsupported and invalid canonical payload currencies" do
    tenant = %{functional_currency: "USD", currency_capability: :multi_currency}

    assert :ok =
             ConnectorCurrencyCapabilities.validate_payload(
               @manifest,
               %{"currency" => "JPY", "settlement_currency" => "USD"},
               tenant
             )

    assert {:error, "Connector does not support currency CAD"} =
             ConnectorCurrencyCapabilities.validate_payload(
               @manifest,
               %{"currency" => "CAD"},
               tenant
             )

    assert {:error, message} =
             ConnectorCurrencyCapabilities.validate_payload(
               @manifest,
               %{"currency" => "US dollars"},
               tenant
             )

    assert message =~ "invalid currency"
  end

  test "single-currency tenants reject foreign setup and ingest values" do
    tenant = %{
      country: "US",
      functional_currency: "USD",
      currency_capability: :single_currency
    }

    assert {:error, message} =
             ConnectorCurrencyCapabilities.validate_settings(
               @manifest,
               %{"settlement_currency" => "EUR"},
               tenant
             )

    assert message =~ "single-currency capability"

    assert {:error, message} =
             ConnectorCurrencyCapabilities.validate_payload(
               @manifest,
               %{"currency" => "KWD"},
               tenant
             )

    assert message =~ "does not allow KWD"
  end

  test "enforces static country restrictions without inferring provider coverage" do
    manifest =
      put_in(
        @manifest,
        ["currencyCapabilities", "countryRestrictions"],
        %{"mode" => "allowlist", "countries" => ["US"]}
      )

    assert {:error, message} =
             ConnectorCurrencyCapabilities.validate_settings(
               manifest,
               %{},
               %{country: "CA", functional_currency: "USD", currency_capability: :multi_currency}
             )

    assert message =~ "tenant country"
  end

  test "rejects settlement fields when the connector cannot preserve them" do
    manifest =
      put_in(
        @manifest,
        ["currencyCapabilities", "settlementCurrency"],
        "not_available"
      )

    assert {:error, "Connector does not support settlement currency payloads"} =
             ConnectorCurrencyCapabilities.validate_payload(
               manifest,
               %{"currency" => "EUR", "settlement_currency" => "USD"},
               %{functional_currency: "USD", currency_capability: :multi_currency}
             )
  end
end
