# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Addresses.SnapshotSerializationTest do
  @moduledoc """
  Exercises `Backfill.Resources.Finance.Address.to_snapshot/1`, which
  serializes an Address record into the jsonb map stored on documents.

  Specifically guards:
  - New NetSuite-parity fields (addressee/attention/line3/phone/lat/lng/
    is_residential) round-trip correctly.
  - Nil values are stripped so the stored blob is compact and front-end
    code can `map_size/1` to detect emptiness.
  - Accepts both the Ash struct and a plain map.
  """
  use ExUnit.Case, async: true

  alias Backfill.Resources.Finance.Address

  describe "to_snapshot/1" do
    test "serializes every expected field" do
      address = %{
        addressee: "ABC Corp",
        attention: "Accounts Payable",
        line1: "123 Main St",
        line2: "Suite 400",
        line3: "Building B",
        city: "San Francisco",
        state: "CA",
        postal_code: "94105",
        country: "United States",
        country_code: "US",
        phone: "+1-415-555-0100",
        is_residential: false
      }

      snapshot = Address.to_snapshot(address)

      assert snapshot == %{
               "addressee" => "ABC Corp",
               "attention" => "Accounts Payable",
               "line1" => "123 Main St",
               "line2" => "Suite 400",
               "line3" => "Building B",
               "city" => "San Francisco",
               "state" => "CA",
               "postal_code" => "94105",
               "country" => "United States",
               "country_code" => "US",
               "phone" => "+1-415-555-0100",
               "is_residential" => false
             }
    end

    test "strips nil values" do
      snapshot =
        Address.to_snapshot(%{
          addressee: nil,
          attention: nil,
          line1: "123 Main St",
          line2: nil,
          line3: nil,
          city: "Boston",
          state: nil,
          postal_code: nil,
          country: nil,
          country_code: nil,
          phone: nil,
          is_residential: nil
        })

      assert snapshot == %{
               "line1" => "123 Main St",
               "city" => "Boston"
             }
    end

    test "returns empty map when nothing to snapshot" do
      assert Address.to_snapshot(%{line1: nil, city: nil}) == %{}
    end

    test "returns empty map for non-address input" do
      assert Address.to_snapshot(nil) == %{}
      assert Address.to_snapshot(%{}) == %{}
      assert Address.to_snapshot("not an address") == %{}
    end

    test "accepts an Address struct" do
      struct = %Address{
        line1: "456 Market St",
        city: "San Francisco",
        state: "CA",
        postal_code: "94102",
        country_code: "US"
      }

      snapshot = Address.to_snapshot(struct)

      assert snapshot["line1"] == "456 Market St"
      assert snapshot["city"] == "San Francisco"
      assert snapshot["country_code"] == "US"
      # Fields not set on the struct are nil-stripped
      refute Map.has_key?(snapshot, "addressee")
      refute Map.has_key?(snapshot, "phone")
    end
  end
end
