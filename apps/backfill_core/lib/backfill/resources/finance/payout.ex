# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Payout do
  @moduledoc """
  Ash resource for payout documents.

  Represents transfers from Stripe balance to external bank accounts.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Stripe,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Ash.Changeset

  postgres do
    table("finance_payouts")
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

    attribute :status, :atom do
      constraints(one_of: [:pending, :in_transit, :paid, :failed, :canceled])
      default(:pending)
      allow_nil?(false)
    end

    attribute(:currency, :string, allow_nil?: false)
    attribute(:amount, :decimal, allow_nil?: false)
    attribute(:arrival_date, :utc_datetime)
    attribute(:method, :string)
    attribute(:payout_type, :string)
    attribute(:description, :string)
    attribute(:destination, :string)
    attribute(:failure_code, :string)
    attribute(:failure_message, :string)

    # Payout reconciliation fields
    # The payout's own balance_transaction ID
    attribute(:balance_transaction_id, :string)
    # Aggregated amounts from constituent balance_transactions
    attribute(:gross_amount, :decimal)
    attribute(:fees_amount, :decimal)
    attribute(:refunds_amount, :decimal)
    attribute(:adjustments_amount, :decimal)
    # Number of transactions included in this payout
    attribute(:transaction_count, :integer)
    # List of balance_transaction IDs included in this payout
    attribute(:balance_transaction_ids, {:array, :string}, default: [])
    # Whether the payout has been reconciled
    attribute(:reconciled, :boolean, default: false)
    attribute(:reconciled_at, :utc_datetime_usec)

    # Reconciliation safety
    # Difference between payout amount and sum of known transaction categories
    attribute(:unmapped_amount, :decimal)
    # True when unmapped_amount is zero (reconciliation balances)
    attribute(:reconciliation_valid, :boolean)

    # Additional reconciliation aggregates
    # Amount from disputes in this payout period
    attribute(:disputes_amount, :decimal)
    # Application fees collected (for Connect platforms)
    attribute(:application_fees_amount, :decimal)
    # Direction: "to_bank" (normal), "from_bank" (instant payout reversal, returns)
    attribute(:direction, :string, default: "to_bank")

    # Multicurrency support
    attribute(:source_currency, :string)
    attribute(:settlement_currency, :string)
    attribute(:exchange_rate, :decimal)

    # Source metadata passthrough for conditional mapping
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

    create :create do
      accept([
        :tenant_id,
        :source_system,
        :source_id,
        :status,
        :currency,
        :amount,
        :arrival_date,
        :method,
        :payout_type,
        :description,
        :destination,
        :failure_code,
        :failure_message,
        :metadata
      ])
    end

    create :ingest_payout do
      description("Upsert canonical payout data for a tenant")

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
          source_system: Map.get(canonical, "source_system") || "api",
          source_id: Map.get(canonical, "source_id"),
          status: Map.get(canonical, "status") || :pending,
          currency: Map.get(canonical, "currency"),
          amount: Map.get(canonical, "amount"),
          arrival_date: Map.get(canonical, "arrival_date"),
          method: Map.get(canonical, "method"),
          payout_type: Map.get(canonical, "type"),
          description: Map.get(canonical, "description"),
          destination: Map.get(canonical, "destination"),
          failure_code: Map.get(canonical, "failure_code"),
          failure_message: Map.get(canonical, "failure_message"),
          # Payout reconciliation fields
          balance_transaction_id: Map.get(canonical, "balance_transaction_id"),
          gross_amount: Map.get(canonical, "gross_amount"),
          fees_amount: Map.get(canonical, "fees_amount"),
          refunds_amount: Map.get(canonical, "refunds_amount"),
          adjustments_amount: Map.get(canonical, "adjustments_amount"),
          transaction_count: Map.get(canonical, "transaction_count"),
          balance_transaction_ids: Map.get(canonical, "balance_transaction_ids") || [],
          reconciled: Map.get(canonical, "reconciled") || false,
          reconciled_at: Map.get(canonical, "reconciled_at"),
          # Reconciliation safety
          unmapped_amount: Map.get(canonical, "unmapped_amount"),
          reconciliation_valid: Map.get(canonical, "reconciliation_valid"),
          # Additional reconciliation aggregates
          disputes_amount: Map.get(canonical, "disputes_amount"),
          application_fees_amount: Map.get(canonical, "application_fees_amount"),
          direction: Map.get(canonical, "direction") || "to_bank",
          # Multicurrency support
          source_currency: Map.get(canonical, "source_currency"),
          settlement_currency: Map.get(canonical, "settlement_currency"),
          exchange_rate: Map.get(canonical, "exchange_rate"),
          # Source metadata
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
