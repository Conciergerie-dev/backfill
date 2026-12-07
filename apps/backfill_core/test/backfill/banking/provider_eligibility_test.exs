# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Banking.ProviderEligibilityTest do
  use ExUnit.Case, async: false

  alias Backfill.Banking.ProviderEligibility

  setup do
    previous = Application.get_env(:backfill_core, ProviderEligibility)

    on_exit(fn ->
      if previous do
        Application.put_env(:backfill_core, ProviderEligibility, previous)
      else
        Application.delete_env(:backfill_core, ProviderEligibility)
      end
    end)

    :ok
  end

  test "single-currency tenants are limited to their configured tenant country" do
    Application.put_env(
      :backfill_core,
      ProviderEligibility,
      stripe_financial_connections_countries: ["US", "CA", "GB"]
    )

    assert {:ok, ["CA"]} =
             ProviderEligibility.countries(:stripe_financial_connections, %{
               country: "CA",
               currency_capability: :single_currency
             })
  end

  test "multi-currency tenants receive only the provider-configured country set" do
    Application.put_env(
      :backfill_core,
      ProviderEligibility,
      stripe_financial_connections_countries: ["gb", "US", "invalid", "GB"]
    )

    assert {:ok, ["GB", "US"]} =
             ProviderEligibility.countries(:stripe_financial_connections, %{
               country: "US",
               currency_capability: :multi_currency
             })
  end

  test "does not infer global support from tenant currency capability" do
    Application.put_env(
      :backfill_core,
      ProviderEligibility,
      stripe_financial_connections_countries: ["US"]
    )

    assert {:error, :bank_country_unsupported} =
             ProviderEligibility.countries(:stripe_financial_connections, %{
               country: "DE",
               currency_capability: :foreign_posting
             })
  end
end
