# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Shared.Address do
  @moduledoc """
  Standardized address structure.

  Used across all canonical schemas that need address information
  (Customer, Vendor, etc.). Field set tracks NetSuite's address book so
  that outbound QBO and NetSuite writers can round-trip without loss.

  ## Fields

  - `addressee` - Name printed on the address (defaults to entity name when blank)
  - `attention` - "Attn:" line, common for B2B mail routing
  - `line1` - First line of the street address
  - `line2` - Second line (apartment, suite, etc.)
  - `line3` - Third line (NetSuite addr3, maps into QBO Line3)
  - `city` - City name
  - `state` - State/province/region
  - `postal_code` - Postal/ZIP code
  - `country` - Country name (free text)
  - `country_code` - ISO 3166-1 alpha-2 country code (e.g., "US", "CA")
  - `phone` - Per-address phone number
  - `lat` - Latitude (nullable decimal)
  - `lng` - Longitude (nullable decimal)
  - `is_residential` - Whether this is a residential delivery address
  - `address_type` - Type of address: `:billing`, `:shipping`, `:mailing`, or `:remit_to`
  - `metadata` - Additional connector-specific data

  ## Examples

      %Address{
        addressee: "ABC Corp",
        attention: "Accounts Payable",
        line1: "123 Main Street",
        line2: "Suite 400",
        city: "San Francisco",
        state: "CA",
        postal_code: "94105",
        country: "United States",
        country_code: "US",
        phone: "+1-415-555-0100",
        address_type: :billing,
        is_residential: false
      }
  """

  defstruct [
    :addressee,
    :attention,
    :line1,
    :line2,
    :line3,
    :city,
    :state,
    :postal_code,
    :country,
    :country_code,
    :phone,
    :lat,
    :lng,
    :address_type,
    is_residential: false,
    metadata: %{}
  ]

  @type address_type :: :billing | :shipping | :mailing | :remit_to

  @type t :: %__MODULE__{
          addressee: String.t() | nil,
          attention: String.t() | nil,
          line1: String.t() | nil,
          line2: String.t() | nil,
          line3: String.t() | nil,
          city: String.t() | nil,
          state: String.t() | nil,
          postal_code: String.t() | nil,
          country: String.t() | nil,
          country_code: String.t() | nil,
          phone: String.t() | nil,
          lat: Decimal.t() | float() | nil,
          lng: Decimal.t() | float() | nil,
          is_residential: boolean(),
          address_type: address_type() | nil,
          metadata: map()
        }
end
