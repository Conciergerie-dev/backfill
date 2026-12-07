# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Changes.ResolveCountryCodeTest do
  @moduledoc """
  Integration tests for the ResolveCountryCode change, exercised through the
  Address `:create`, `:update`, and `:upsert` actions where it is wired up.

  Guards three invariants:
  - Blank `country_code` gets filled from `country` via
    `Backfill.Addresses.CountryCode.resolve/1`.
  - An explicitly supplied `country_code` is never overwritten — callers can
    ship their own ISO code without it being clobbered.
  - When `country` is unknown, `country_code` stays nil rather than being
    backfilled with garbage.
  """
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Finance
  alias Backfill.TenantsFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()

    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "cust-resolve-#{System.unique_integer([:positive])}",
            "name" => "Resolve Country Test"
          }
        },
        tenant: tenant.id
      )

    %{tenant: tenant, customer: customer}
  end

  defp base_attrs(customer, overrides) do
    Map.merge(
      %{
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "billing",
        line1: "1 Resolve Way",
        source_system: "test",
        source_id: "resolve-addr-#{System.unique_integer([:positive])}"
      },
      overrides
    )
  end

  describe "on create" do
    test "fills country_code from a long-form country name", %{
      tenant: tenant,
      customer: customer
    } do
      attrs = base_attrs(customer, %{country: "United States"}) |> Map.put(:tenant_id, tenant.id)

      {:ok, address} = Finance.create_address(attrs, authorize?: false, tenant: tenant.id)

      assert address.country == "United States"
      assert address.country_code == "US"
    end

    test "fills country_code from a common alias", %{tenant: tenant, customer: customer} do
      attrs = base_attrs(customer, %{country: "UK"}) |> Map.put(:tenant_id, tenant.id)

      {:ok, address} = Finance.create_address(attrs, authorize?: false, tenant: tenant.id)

      assert address.country_code == "GB"
    end

    test "preserves an explicitly supplied country_code", %{tenant: tenant, customer: customer} do
      attrs =
        base_attrs(customer, %{country: "United States", country_code: "ZZ"})
        |> Map.put(:tenant_id, tenant.id)

      {:ok, address} = Finance.create_address(attrs, authorize?: false, tenant: tenant.id)

      assert address.country_code == "ZZ"
    end

    test "leaves country_code nil when country is unknown", %{
      tenant: tenant,
      customer: customer
    } do
      attrs = base_attrs(customer, %{country: "Atlantis"}) |> Map.put(:tenant_id, tenant.id)

      {:ok, address} = Finance.create_address(attrs, authorize?: false, tenant: tenant.id)

      assert address.country == "Atlantis"
      assert is_nil(address.country_code)
    end

    test "leaves country_code nil when country is nil", %{tenant: tenant, customer: customer} do
      attrs = base_attrs(customer, %{}) |> Map.put(:tenant_id, tenant.id)

      {:ok, address} = Finance.create_address(attrs, authorize?: false, tenant: tenant.id)

      assert is_nil(address.country)
      assert is_nil(address.country_code)
    end
  end

  describe "on update" do
    test "fills country_code when country is updated and code was blank", %{
      tenant: tenant,
      customer: customer
    } do
      {:ok, address} =
        base_attrs(customer, %{})
        |> Map.put(:tenant_id, tenant.id)
        |> Finance.create_address(authorize?: false, tenant: tenant.id)

      assert is_nil(address.country_code)

      {:ok, updated} =
        Finance.update_address(
          address,
          %{country: "Canada"},
          authorize?: false,
          tenant: tenant.id
        )

      assert updated.country_code == "CA"
    end

    test "preserves an explicitly updated country_code", %{tenant: tenant, customer: customer} do
      {:ok, address} =
        base_attrs(customer, %{country: "United States"})
        |> Map.put(:tenant_id, tenant.id)
        |> Finance.create_address(authorize?: false, tenant: tenant.id)

      assert address.country_code == "US"

      {:ok, updated} =
        Finance.update_address(
          address,
          %{country: "Germany", country_code: "XX"},
          authorize?: false,
          tenant: tenant.id
        )

      assert updated.country == "Germany"
      assert updated.country_code == "XX"
    end
  end

  describe "on upsert" do
    test "fills country_code on first upsert", %{tenant: tenant, customer: customer} do
      attrs =
        base_attrs(customer, %{country: "France"})
        |> Map.put(:tenant_id, tenant.id)

      {:ok, address} = Finance.upsert_address(attrs, authorize?: false, tenant: tenant.id)

      assert address.country_code == "FR"
    end

    test "updates country_code when country changes on re-upsert", %{
      tenant: tenant,
      customer: customer
    } do
      attrs =
        base_attrs(customer, %{country: "United States"})
        |> Map.put(:tenant_id, tenant.id)

      {:ok, first} = Finance.upsert_address(attrs, authorize?: false, tenant: tenant.id)
      assert first.country_code == "US"

      {:ok, second} =
        Finance.upsert_address(
          Map.put(attrs, :country, "Canada"),
          authorize?: false,
          tenant: tenant.id
        )

      assert second.id == first.id
      assert second.country == "Canada"
      assert second.country_code == "CA"
    end
  end
end
