# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Addresses.SnapshotTest do
  @moduledoc """
  Tests for `Backfill.Addresses.Snapshot.attrs_for/3`, the helper that
  builds the jsonb snapshot attribute map documents merge at issue time.

  Covers:
  - Happy path: a customer with default billing + shipping addresses yields
    a map carrying both snapshots plus the reporting-column shortcuts
    (`billing_state`, `billing_country_code`).
  - nil `addressable_id` short-circuits to `%{}` so reactor steps can merge
    unconditionally.
  - Customer with no default addresses returns `%{}`.
  - Only billing (no shipping) omits `shipping_address` from the result.
  """
  use Backfill.DataCase, async: true

  alias Backfill.Addresses.Snapshot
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
            "source_id" => "cust-snap-#{System.unique_integer([:positive])}",
            "name" => "Snapshot Helper Customer"
          }
        },
        tenant: tenant.id
      )

    %{tenant: tenant, customer: customer}
  end

  defp create_address!(tenant, attrs) do
    {:ok, address} =
      Finance.create_address(
        Map.merge(%{tenant_id: tenant.id}, attrs),
        authorize?: false,
        tenant: tenant.id
      )

    address
  end

  describe "attrs_for/3" do
    test "returns %{} when addressable_id is nil", %{tenant: tenant} do
      assert Snapshot.attrs_for(tenant.id, "customer", nil) == %{}
    end

    test "returns %{} when the entity has no addresses", %{tenant: tenant, customer: customer} do
      assert Snapshot.attrs_for(tenant.id, "customer", customer.id) == %{}
    end

    test "returns %{} when the entity has addresses but none are flagged default", %{
      tenant: tenant,
      customer: customer
    } do
      create_address!(tenant, %{
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "billing",
        is_default_billing: false,
        is_default_shipping: false,
        line1: "Non-default",
        source_system: "test",
        source_id: "snap-nondefault-#{System.unique_integer([:positive])}"
      })

      assert Snapshot.attrs_for(tenant.id, "customer", customer.id) == %{}
    end

    test "returns billing snapshot + reporting columns when only billing exists", %{
      tenant: tenant,
      customer: customer
    } do
      create_address!(tenant, %{
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "billing",
        is_default_billing: true,
        line1: "1 Billing Way",
        city: "Austin",
        state: "TX",
        postal_code: "73301",
        country: "United States",
        country_code: "US",
        source_system: "test",
        source_id: "snap-b-#{System.unique_integer([:positive])}"
      })

      attrs = Snapshot.attrs_for(tenant.id, "customer", customer.id)

      assert attrs.billing_state == "TX"
      assert attrs.billing_country_code == "US"
      assert attrs.billing_address["line1"] == "1 Billing Way"
      assert attrs.billing_address["city"] == "Austin"
      assert attrs.billing_address["state"] == "TX"
      assert attrs.billing_address["country_code"] == "US"
      refute Map.has_key?(attrs, :shipping_address)
    end

    test "returns both billing and shipping snapshots when both defaults exist", %{
      tenant: tenant,
      customer: customer
    } do
      create_address!(tenant, %{
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "billing",
        is_default_billing: true,
        line1: "100 Billing Blvd",
        city: "Austin",
        state: "TX",
        country_code: "US",
        source_system: "test",
        source_id: "snap-both-b-#{System.unique_integer([:positive])}"
      })

      create_address!(tenant, %{
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "shipping",
        is_default_shipping: true,
        line1: "200 Shipping St",
        city: "Dallas",
        state: "TX",
        country_code: "US",
        source_system: "test",
        source_id: "snap-both-s-#{System.unique_integer([:positive])}"
      })

      attrs = Snapshot.attrs_for(tenant.id, "customer", customer.id)

      assert attrs.billing_address["line1"] == "100 Billing Blvd"
      assert attrs.shipping_address["line1"] == "200 Shipping St"
      assert attrs.billing_state == "TX"
      assert attrs.billing_country_code == "US"
    end

    test "strips nil values from the snapshot maps", %{tenant: tenant, customer: customer} do
      create_address!(tenant, %{
        addressable_type: "customer",
        addressable_id: customer.id,
        address_type: "billing",
        is_default_billing: true,
        line1: "Sparse Address",
        city: "Boston",
        # no state, no postal, no country, no country_code
        source_system: "test",
        source_id: "snap-sparse-#{System.unique_integer([:positive])}"
      })

      attrs = Snapshot.attrs_for(tenant.id, "customer", customer.id)

      assert attrs.billing_address["line1"] == "Sparse Address"
      assert attrs.billing_address["city"] == "Boston"
      # `is_residential` has a non-null default of false on the schema, so it
      # is always present in the snapshot. Everything else should be stripped.
      refute Map.has_key?(attrs.billing_address, "state")
      refute Map.has_key?(attrs.billing_address, "postal_code")
      refute Map.has_key?(attrs.billing_address, "country")
      refute Map.has_key?(attrs.billing_address, "country_code")

      # Nil state/country_code fall out of the top-level attrs entirely.
      refute Map.has_key?(attrs, :billing_state)
      refute Map.has_key?(attrs, :billing_country_code)
    end

    test "scopes reads by tenant — addresses in another tenant are ignored", %{
      tenant: tenant_a,
      customer: customer_a
    } do
      create_address!(tenant_a, %{
        addressable_type: "customer",
        addressable_id: customer_a.id,
        address_type: "billing",
        is_default_billing: true,
        line1: "Tenant A Billing",
        state: "CA",
        country_code: "US",
        source_system: "test",
        source_id: "snap-scope-#{System.unique_integer([:positive])}"
      })

      tenant_b = TenantsFixtures.tenant_fixture()

      # Same addressable_id, but from tenant B's perspective — should see nothing.
      assert Snapshot.attrs_for(tenant_b.id, "customer", customer_a.id) == %{}
    end
  end
end
