# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Deposit do
  @moduledoc """
  Ash resource for deposit documents.

  A Deposit groups multiple received Payments/SalesReceipts into a single
  bank deposit. When multiple checks are deposited, the bank sees one
  transaction — the Deposit captures which individual payments compose
  that total.

  Line items live in the canonical version payload; this resource stores
  summary-level attributes for querying and display.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Banking,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  @statuses ~w(pending deposited void)a

  postgres do
    table("finance_deposits")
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

    # Source tracking
    attribute(:source_system, :string, allow_nil?: false)
    attribute(:source_id, :string, allow_nil?: false)
    attribute(:subsidiary_id, :string)

    # Deposit details
    attribute(:document_number, :string)

    attribute :status, :atom do
      constraints(one_of: [:pending, :deposited, :void])
      default(:pending)
      allow_nil?(false)
    end

    attribute(:currency, :string, allow_nil?: false)
    attribute(:total_amount, :decimal, allow_nil?: false)
    attribute(:deposit_date, :date)
    attribute(:memo, :string)

    # Bank account
    attribute(:deposit_to_account_id, :uuid)

    # Denormalized for UI display
    attribute(:line_count, :integer, default: 0)

    # Cash back (QBO feature)
    attribute(:cashback_amount, :decimal)

    attribute(:metadata, :map, default: %{})

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:source_identity, [:tenant_id, :connection_id, :source_system, :source_id],
      nils_distinct?: false
    )
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    has_many(:versions, Backfill.Resources.CanonicalVersion, destination_attribute: :document_id)

    has_many :document_lines, Backfill.Resources.DocumentLine do
      destination_attribute(:document_id)
      filter(expr(version.latest == true))
    end
  end

  actions do
    defaults([:read])

    destroy :destroy do
      primary?(true)
      require_atomic?(false)
    end

    update :update do
      primary?(true)
      require_atomic?(false)

      accept([
        :document_number,
        :status,
        :currency,
        :total_amount,
        :deposit_date,
        :subsidiary_id,
        :memo,
        :deposit_to_account_id,
        :line_count,
        :cashback_amount,
        :metadata
      ])
    end

    update :void do
      description("Void a deposit")
      require_atomic?(false)

      accept([])

      validate(fn changeset, _ctx ->
        if changeset.data.status == :void do
          {:error, field: :status, message: "deposit is already voided"}
        else
          :ok
        end
      end)

      change(fn changeset, _ctx ->
        Ash.Changeset.force_change_attribute(changeset, :status, :void)
      end)

      change({Backfill.Changes.TombstoneAfterVoid, document_type: "finance.deposit"})
    end

    create :ingest do
      primary?(true)
      upsert?(true)
      upsert_identity(:source_identity)

      accept([
        :tenant_id,
        :connection_id,
        :source_system,
        :source_id,
        :subsidiary_id,
        :document_number,
        :status,
        :currency,
        :total_amount,
        :deposit_date,
        :memo,
        :deposit_to_account_id,
        :line_count,
        :cashback_amount,
        :metadata
      ])
    end
  end

  def statuses, do: @statuses
end
