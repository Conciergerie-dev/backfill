# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.SourcePayload do
  @moduledoc """
  Ash resource for storing raw source payloads from external systems.

  Stores the original webhook/API payloads from source platforms (Stripe, QuickBooks)
  before canonical transformation. Enables audit trails, debugging, and replay capabilities.

  Payloads are encrypted at rest and optionally compressed for storage efficiency.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Document,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Tenant

  postgres do
    table("source_payloads")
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
    end

    attribute :version_id, :uuid do
      allow_nil?(false)
      description("Reference to the canonical version this payload produced")
    end

    attribute :source_system, :string do
      allow_nil?(false)
      description("Source platform identifier: stripe, quickbooks, etc.")
    end

    attribute :source_event_id, :string do
      description("Original event ID from source (e.g., Stripe evt_xxx)")
    end

    attribute :source_event_type, :string do
      description("Event type from source (e.g., invoice.paid)")
    end

    attribute :payload_hash, :string do
      allow_nil?(false)
      description("SHA-256 hash of raw payload for deduplication and integrity")
    end

    attribute :encrypted_payload, Backfill.Types.EncryptedPayload do
      allow_nil?(false)
      sensitive?(true)
      description("Encrypted and optionally compressed raw payload")
    end

    attribute :payload_size, :integer do
      allow_nil?(false)
      description("Original payload size in bytes before compression/encryption")
    end

    attribute :received_at, :utc_datetime_usec do
      allow_nil?(false)
      description("When the payload was received from source")
    end

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:version_unique, [:version_id])
    identity(:source_event, [:tenant_id, :source_system, :source_event_id])
  end

  relationships do
    belongs_to :tenant, Tenant do
      attribute_type(:uuid)
      source_attribute(:tenant_id)
    end

    belongs_to :version, CanonicalVersion do
      attribute_type(:uuid)
      source_attribute(:version_id)
    end
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :version_id,
        :source_system,
        :source_event_id,
        :source_event_type,
        :payload_hash,
        :encrypted_payload,
        :payload_size,
        :received_at
      ])
    end

    read :for_version do
      description("Get source payload for a specific canonical version")
      argument(:version_id, :uuid, allow_nil?: false)
      filter(expr(version_id == ^arg(:version_id)))
      get?(true)
    end

    read :by_source_event do
      description("Find source payloads by source system and event ID")
      argument(:source_system, :string, allow_nil?: false)
      argument(:source_event_id, :string, allow_nil?: false)

      filter(
        expr(source_system == ^arg(:source_system) and source_event_id == ^arg(:source_event_id))
      )
    end

    read :by_payload_hash do
      description("Find source payloads by content hash")
      argument(:payload_hash, :string, allow_nil?: false)
      filter(expr(payload_hash == ^arg(:payload_hash)))
    end
  end
end
