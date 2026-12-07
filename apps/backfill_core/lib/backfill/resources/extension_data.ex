# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.ExtensionData do
  @moduledoc """
  Generic storage for extension data.

  All extensions store their per-resource state here using JSONB.
  Type safety is enforced at the application layer via embedded schemas.

  This approach is simpler and more performant than EAV (NetSuite-style),
  leveraging PostgreSQL's native JSONB with GIN indexing.

  ## Storage Model

  Each record represents extension-specific data attached to a canonical resource:
  - `extension_key` - The extension identifier (e.g., "payment_links")
  - `resource_type` - The canonical resource type (e.g., "invoice")
  - `resource_id` - The canonical resource's UUID
  - `data` - JSONB payload (schema defined by extension)

  ## Example

      # Payment link for an invoice
      %ExtensionData{
        extension_key: "payment_links",
        resource_type: "invoice",
        resource_id: "550e8400-e29b-41d4-a716-446655440000",
        data: %{
          "stripe_payment_link_id" => "plink_xxx",
          "url" => "https://buy.stripe.com/xxx",
          "status" => "active"
        }
      }
  """
  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("extension_data")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)

    attribute :tenant_id, :uuid do
      allow_nil?(false)
      public?(true)
    end

    attribute :extension_key, :string do
      allow_nil?(false)
      public?(true)
      description("The extension identifier (e.g., 'payment_links')")
    end

    attribute :resource_type, :string do
      allow_nil?(false)
      public?(true)
      description("The canonical resource type (e.g., 'invoice', 'customer')")
    end

    attribute :resource_id, :uuid do
      allow_nil?(false)
      public?(true)
      description("The canonical resource's UUID")
    end

    attribute :data, :map do
      allow_nil?(false)
      default(%{})
      public?(true)
      description("JSONB payload - schema defined by extension")
    end

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_resource, [:tenant_id, :extension_key, :resource_type, :resource_id])
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      accept([:tenant_id, :extension_key, :resource_type, :resource_id, :data])
      upsert?(true)
      upsert_identity(:unique_resource)
      upsert_fields([:data, :updated_at])
    end

    update :update do
      accept([:data])
    end

    read :for_resource do
      argument(:extension_key, :string, allow_nil?: false)
      argument(:resource_type, :string, allow_nil?: false)
      argument(:resource_id, :uuid, allow_nil?: false)

      filter(
        expr(
          extension_key == ^arg(:extension_key) and
            resource_type == ^arg(:resource_type) and
            resource_id == ^arg(:resource_id)
        )
      )
    end

    read :for_extension do
      argument(:extension_key, :string, allow_nil?: false)
      argument(:resource_type, :string, allow_nil?: false)

      filter(
        expr(
          extension_key == ^arg(:extension_key) and
            resource_type == ^arg(:resource_type)
        )
      )
    end

    read :by_status do
      argument(:extension_key, :string, allow_nil?: false)
      argument(:resource_type, :string, allow_nil?: false)
      argument(:status, :string, allow_nil?: false)

      filter(
        expr(
          extension_key == ^arg(:extension_key) and
            resource_type == ^arg(:resource_type) and
            fragment("data->>'status' = ?", ^arg(:status))
        )
      )
    end

    read :by_field do
      argument(:extension_key, :string, allow_nil?: false)
      argument(:resource_type, :string, allow_nil?: false)
      argument(:field_name, :string, allow_nil?: false)
      argument(:field_value, :string, allow_nil?: false)

      filter(
        expr(
          extension_key == ^arg(:extension_key) and
            resource_type == ^arg(:resource_type) and
            fragment("data->>? = ?", ^arg(:field_name), ^arg(:field_value))
        )
      )
    end
  end
end
