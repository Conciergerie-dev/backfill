# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.InventoryAdjustment do
  @moduledoc """
  Ash resource for inventory adjustment canonical documents.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Procurement,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("finance_inventory_adjustments")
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
    attribute(:document_number, :string)
    # Reference to Finance.Account source_id
    attribute(:adjustment_account_id, :string)
    attribute(:total_amount, :decimal)
    attribute(:currency, :string, allow_nil?: false)
    attribute(:subsidiary_id, :string)
    attribute(:status, :string, default: "posted")
    attribute(:adjustment_date, :date)
    attribute(:line_items, {:array, :map}, default: [])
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
        :connection_id,
        :source_system,
        :source_id,
        :document_number,
        :adjustment_account_id,
        :total_amount,
        :currency,
        :subsidiary_id,
        :status,
        :adjustment_date,
        :line_items,
        :metadata
      ])
    end
  end
end
