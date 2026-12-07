# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.PaymentMethod do
  @moduledoc """
  Ash resource for payment method canonical documents.

  Payment methods represent the ways customers can pay (Cash, Check,
  Credit Card, etc.) and can be associated with payments and sales receipts.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("finance_payment_methods")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:connection_id, :uuid, allow_nil?: true)
    attribute(:source_system, :string, allow_nil?: false)
    attribute(:source_id, :string, allow_nil?: false)
    attribute(:name, :string, allow_nil?: false)
    # e.g., "CREDIT_CARD", "NON_CREDIT_CARD", "OTHER"
    attribute(:type, :string)
    attribute(:active, :boolean, default: true)
    attribute(:metadata, :map, default: %{})
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    # With attribute-based multitenancy, tenant_id must be in the identity
    # because AshPostgres adds it to the ON CONFLICT clause
    identity(:source_identity, [:tenant_id, :connection_id, :source_system, :source_id])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :update, :destroy])

    create :ingest do
      primary?(true)
      upsert?(true)
      upsert_identity(:source_identity)

      accept([
        :tenant_id,
        :source_system,
        :source_id,
        :name,
        :type,
        :active,
        :metadata
      ])
    end

    read :by_source do
      description("List payment methods filtered by source system")
      argument(:source_system, :string, allow_nil?: false)

      filter(expr(source_system == ^arg(:source_system)))
    end

    read :active_by_source do
      description("List active payment methods for a source system")
      argument(:source_system, :string, allow_nil?: false)

      filter(expr(source_system == ^arg(:source_system) and active == true))
    end

    read :by_type do
      description("List payment methods by type")
      argument(:payment_type, :string, allow_nil?: false)

      filter(expr(type == ^arg(:payment_type)))
    end
  end
end
