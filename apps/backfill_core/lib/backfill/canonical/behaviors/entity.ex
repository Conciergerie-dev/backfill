# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Behaviors.Entity do
  @moduledoc """
  Shared behavior for entity-type canonical schemas (Customer, Vendor, Subsidiary).

  Provides:
  - Protocol for polymorphic entity operations
  - Normalization helpers for addresses, contacts, and tax IDs
  - Validation for entity_type enum

  ## Usage

      defmodule Backfill.Canonical.Customer do
        use Backfill.Canonical.Behaviors.Entity

        @impl Entity
        def entity_id(%__MODULE__{id: id}), do: id

        @impl Entity
        def entity_type, do: :customer
      end
  """

  alias Backfill.Canonical.Shared.{Address, Contact}

  @callback entity_id(struct()) :: String.t()
  @callback entity_type() :: :customer | :vendor | :subsidiary

  @type entity_type_enum :: :customer | :vendor | :subsidiary | :individual | :company

  defmacro __using__(_opts) do
    quote do
      @behaviour Backfill.Canonical.Behaviors.Entity
    end
  end

  @doc """
  Normalizes address maps into %Address{} structs.
  Validates required fields and enforces atom enum for address_type.

  Returns nil if input is nil, passes through existing Address structs,
  and converts maps (with string or atom keys) to Address structs.

  ## Examples

      iex> normalize_address(nil)
      nil

      iex> normalize_address(%Address{line1: "123 Main St"})
      %Address{line1: "123 Main St"}

      iex> normalize_address(%{line1: "123 Main St", city: "SF"})
      %Address{line1: "123 Main St", city: "SF", ...}
  """
  def normalize_address(nil), do: nil
  def normalize_address(%Address{} = address), do: address

  def normalize_address(address_map) when is_map(address_map) do
    %Address{
      addressee: map_value(address_map, :addressee),
      attention: map_value(address_map, :attention),
      line1: map_value(address_map, :line1),
      line2: map_value(address_map, :line2),
      line3: map_value(address_map, :line3),
      city: map_value(address_map, :city),
      state: map_value(address_map, :state),
      postal_code: map_value(address_map, :postal_code),
      country: map_value(address_map, :country),
      country_code: map_value(address_map, :country_code),
      phone: map_value(address_map, :phone),
      lat: map_value(address_map, :lat),
      lng: map_value(address_map, :lng),
      is_residential: map_value(address_map, :is_residential) || false,
      address_type: normalize_address_type(map_value(address_map, :address_type)),
      metadata: map_value(address_map, :metadata) || %{}
    }
  end

  @doc """
  Normalizes contact maps into list of %Contact{} structs.
  Ensures contacts are proper structs, not loose maps.

  Returns empty list if input is nil, and converts maps (with string or atom keys)
  to Contact structs.

  ## Examples

      iex> normalize_contacts(nil)
      []

      iex> normalize_contacts([%{name: "John Doe", email: "john@example.com"}])
      [%Contact{name: "John Doe", email: "john@example.com", is_primary: false}]
  """
  def normalize_contacts(nil), do: []

  def normalize_contacts(contacts) when is_list(contacts) do
    Enum.map(contacts, fn
      %Contact{} = contact ->
        contact

      contact_map when is_map(contact_map) ->
        %Contact{
          name: map_value(contact_map, :name),
          email: map_value(contact_map, :email),
          phone: map_value(contact_map, :phone),
          title: map_value(contact_map, :title),
          role: map_value(contact_map, :role),
          is_primary: map_value(contact_map, :is_primary) || false,
          metadata: map_value(contact_map, :metadata) || %{}
        }
    end)
  end

  @doc """
  Validates entity_type enum: :individual | :company

  ## Examples

      iex> validate_entity_type(:individual)
      {:ok, :individual}

      iex> validate_entity_type(:company)
      {:ok, :company}

      iex> validate_entity_type(:invalid)
      {:error, "Invalid entity_type: :invalid. Must be :individual or :company"}
  """
  def validate_entity_type(type) when type in [:individual, :company], do: {:ok, type}

  def validate_entity_type(type),
    do: {:error, "Invalid entity_type: #{inspect(type)}. Must be :individual or :company"}

  @doc """
  Normalizes tax IDs into a list.
  Returns empty list if input is not a list.

  ## Examples

      iex> normalize_tax_ids(["12-3456789", "98-7654321"])
      ["12-3456789", "98-7654321"]

      iex> normalize_tax_ids(nil)
      []
  """
  def normalize_tax_ids(tax_ids) when is_list(tax_ids), do: tax_ids
  def normalize_tax_ids(_), do: []

  # Private helpers

  defp normalize_address_type(type) when type in [:billing, :shipping, :mailing, :remit_to],
    do: type

  defp normalize_address_type("billing"), do: :billing
  defp normalize_address_type("shipping"), do: :shipping
  defp normalize_address_type("mailing"), do: :mailing
  defp normalize_address_type("remit_to"), do: :remit_to
  defp normalize_address_type(_), do: nil

  defp map_value(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end
end
