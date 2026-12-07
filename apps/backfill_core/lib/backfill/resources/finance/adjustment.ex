# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Adjustment do
  @moduledoc """
  Ash resource for adjustment documents.

  Represents manual balance adjustments from Stripe:
  - Manual corrections by Stripe support
  - Reversals of incorrect transactions
  - Tax refunds
  - Other balance adjustments

  These adjustments appear as balance transactions but don't have a primary
  charge or refund source document.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Stripe,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Ash.Changeset

  postgres do
    table("finance_adjustments")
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
    attribute(:source_system, :string, allow_nil?: false, default: "stripe")
    attribute(:source_id, :string, allow_nil?: false)

    # Adjustment-specific fields
    attribute(:adjustment_type, :string, allow_nil?: false)
    attribute(:status, :string, default: "pending")
    attribute(:currency, :string, allow_nil?: false)
    attribute(:amount, :decimal, allow_nil?: false)
    attribute(:description, :string)
    attribute(:reason, :string)
    attribute(:reporting_category, :string)

    # Balance transaction tracking
    attribute(:balance_transaction_id, :string)
    attribute(:payout_id, :string)

    # Multicurrency support
    attribute(:source_currency, :string)
    attribute(:settlement_currency, :string)
    attribute(:exchange_rate, :decimal)

    # Source metadata passthrough
    attribute(:source_metadata, :map, default: %{})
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
      description("Upsert canonical adjustment data for a tenant")

      accept([])

      argument(:tenant_id, :uuid, allow_nil?: false)
      argument(:canonical, :map, allow_nil?: false)

      upsert?(true)
      upsert_identity(:source_identity)

      change(fn changeset, _ctx ->
        tenant_id = Changeset.get_argument(changeset, :tenant_id)
        canonical = Changeset.get_argument(changeset, :canonical)

        attrs = %{
          tenant_id: tenant_id,
          connection_id: Map.get(canonical, "connection_id"),
          source_system: Map.get(canonical, "source_system") || "stripe",
          source_id: Map.get(canonical, "source_id"),
          adjustment_type: Map.get(canonical, "adjustment_type"),
          status: Map.get(canonical, "status") || "pending",
          currency: Map.get(canonical, "currency"),
          amount: Map.get(canonical, "amount"),
          description: Map.get(canonical, "description"),
          reason: Map.get(canonical, "reason"),
          reporting_category: Map.get(canonical, "reporting_category"),
          balance_transaction_id: Map.get(canonical, "balance_transaction_id"),
          payout_id: Map.get(canonical, "payout_id"),
          source_currency: Map.get(canonical, "source_currency"),
          settlement_currency: Map.get(canonical, "settlement_currency"),
          exchange_rate: Map.get(canonical, "exchange_rate"),
          source_metadata: Map.get(canonical, "source_metadata") || %{},
          metadata: Map.get(canonical, "metadata") || %{}
        }

        Enum.reduce(attrs, changeset, fn {field, value}, acc ->
          Changeset.force_change_attribute(acc, field, value)
        end)
      end)
    end
  end
end
