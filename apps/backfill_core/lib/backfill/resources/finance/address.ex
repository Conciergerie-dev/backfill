# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Address do
  @moduledoc """
  First-class address resource for customers and vendors.

  Replaces unstructured JSONB address maps with proper string columns
  for SQL-level queryability. Polymorphic ownership via addressable_type
  and addressable_id.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Finance,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("finance_addresses")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:addressable_type, :string, allow_nil?: false)
    attribute(:addressable_id, :uuid, allow_nil?: false)
    attribute(:label, :string)
    attribute(:address_type, :string)
    attribute(:is_default_billing, :boolean, default: false)
    attribute(:is_default_shipping, :boolean, default: false)
    attribute(:addressee, :string)
    attribute(:attention, :string)
    attribute(:line1, :string)
    attribute(:line2, :string)
    attribute(:line3, :string)
    attribute(:city, :string)
    attribute(:state, :string)
    attribute(:postal_code, :string)
    attribute(:country, :string)
    attribute(:country_code, :string)
    attribute(:phone, :string)
    attribute(:lat, :decimal)
    attribute(:lng, :decimal)
    attribute(:is_residential, :boolean, default: false, allow_nil?: false)
    attribute(:source_system, :string)
    attribute(:source_id, :string)
    attribute(:metadata, :map, default: %{})

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:source_identity, [
      :tenant_id,
      :addressable_type,
      :addressable_id,
      :source_system,
      :source_id
    ])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      accept([
        :tenant_id,
        :addressable_type,
        :addressable_id,
        :label,
        :address_type,
        :is_default_billing,
        :is_default_shipping,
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
        :is_residential,
        :source_system,
        :source_id,
        :metadata
      ])

      change(Backfill.Resources.Changes.ResolveCountryCode)
      change(Backfill.Resources.Changes.ClearAddressDefaults)
    end

    update :update do
      require_atomic?(false)

      accept([
        :label,
        :address_type,
        :is_default_billing,
        :is_default_shipping,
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
        :is_residential,
        :metadata
      ])

      change(Backfill.Resources.Changes.ResolveCountryCode)
      change(Backfill.Resources.Changes.ClearAddressDefaults)
    end

    create :upsert do
      description("Upsert address by source identity")

      accept([
        :tenant_id,
        :addressable_type,
        :addressable_id,
        :label,
        :address_type,
        :is_default_billing,
        :is_default_shipping,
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
        :is_residential,
        :source_system,
        :source_id,
        :metadata
      ])

      upsert?(true)
      upsert_identity(:source_identity)

      upsert_fields([
        :label,
        :address_type,
        :is_default_billing,
        :is_default_shipping,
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
        :is_residential,
        :metadata
      ])

      change(Backfill.Resources.Changes.ResolveCountryCode)
      change(Backfill.Resources.Changes.ClearAddressDefaults)
    end

    read :for_entity do
      description("List addresses for a specific entity")
      argument(:addressable_type, :string, allow_nil?: false)
      argument(:addressable_id, :uuid, allow_nil?: false)

      filter(
        expr(
          addressable_type == ^arg(:addressable_type) and
            addressable_id == ^arg(:addressable_id)
        )
      )
    end

    read :default_billing do
      description("Get the default billing address for an entity")
      argument(:addressable_type, :string, allow_nil?: false)
      argument(:addressable_id, :uuid, allow_nil?: false)

      filter(
        expr(
          addressable_type == ^arg(:addressable_type) and
            addressable_id == ^arg(:addressable_id) and
            is_default_billing == true
        )
      )
    end

    read :default_shipping do
      description("Get the default shipping address for an entity")
      argument(:addressable_type, :string, allow_nil?: false)
      argument(:addressable_id, :uuid, allow_nil?: false)

      filter(
        expr(
          addressable_type == ^arg(:addressable_type) and
            addressable_id == ^arg(:addressable_id) and
            is_default_shipping == true
        )
      )
    end
  end

  @doc """
  Convert an Address record to a map suitable for JSONB snapshot storage.
  """
  def to_snapshot(address) when is_map(address) and is_map_key(address, :line1) do
    %{
      "addressee" => Map.get(address, :addressee),
      "attention" => Map.get(address, :attention),
      "line1" => Map.get(address, :line1),
      "line2" => Map.get(address, :line2),
      "line3" => Map.get(address, :line3),
      "city" => Map.get(address, :city),
      "state" => Map.get(address, :state),
      "postal_code" => Map.get(address, :postal_code),
      "country" => Map.get(address, :country),
      "country_code" => Map.get(address, :country_code),
      "phone" => Map.get(address, :phone),
      "lat" => Map.get(address, :lat),
      "lng" => Map.get(address, :lng),
      "is_residential" => Map.get(address, :is_residential)
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  def to_snapshot(_), do: %{}
end
