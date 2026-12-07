# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.SalesOrder do
  @moduledoc """
  Ash resource for sales order canonical documents.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Procurement,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Ash.Changeset
  alias Backfill.Resources.Finance.CustomerResolver

  @statuses [
    :draft,
    :open,
    :partially_fulfilled,
    :fulfilled,
    :partially_invoiced,
    :invoiced,
    :closed,
    :canceled,
    :void
  ]

  @approval_statuses [:draft, :pending_approval, :approved, :rejected, :void]

  postgres do
    table("finance_sales_orders")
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
    attribute(:subsidiary_id, :string)
    attribute(:customer_id, :uuid)

    attribute :status, :atom do
      constraints(one_of: @statuses)
      default(:draft)
      allow_nil?(false)
    end

    attribute :approval_status, :atom do
      constraints(one_of: @approval_statuses)
      default(:draft)
      allow_nil?(false)
    end

    attribute(:currency, :string, allow_nil?: false)
    attribute(:total_amount, :decimal, allow_nil?: false)
    attribute(:subtotal, :decimal)
    attribute(:tax_amount, :decimal)
    attribute(:discount_amount, :decimal)
    attribute(:issued_at, :utc_datetime_usec)
    attribute(:metadata, :map, default: %{})
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    # With attribute-based multitenancy, tenant_id must be in the identity
    # because AshPostgres adds it to the ON CONFLICT clause.
    identity(:source_identity, [:tenant_id, :connection_id, :source_system, :source_id],
      nils_distinct?: false
    )
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to :customer, Backfill.Resources.Finance.Customer do
      attribute_type(:uuid)
      source_attribute(:customer_id)
      allow_nil?(true)
    end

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
      require_atomic?(false)

      accept([
        :document_number,
        :subsidiary_id,
        :customer_id,
        :status,
        :approval_status,
        :currency,
        :total_amount,
        :subtotal,
        :tax_amount,
        :discount_amount,
        :issued_at,
        :metadata
      ])
    end

    update :void do
      description("Void a sales order")
      require_atomic?(false)

      accept([])

      validate(fn changeset, _ctx ->
        if changeset.data.status in [:void, :canceled] or changeset.data.approval_status == :void do
          {:error, field: :status, message: "sales order is already voided"}
        else
          :ok
        end
      end)

      change(fn changeset, _ctx ->
        changeset
        |> Changeset.force_change_attribute(:status, :void)
        |> Changeset.force_change_attribute(:approval_status, :void)
      end)

      change({Backfill.Changes.TombstoneAfterVoid, document_type: "finance.sales_order"})
    end

    update :backfill_rollups do
      description("Backfill persisted sales order rollup fields from reconciled totals")
      require_atomic?(false)

      accept([
        :subtotal,
        :tax_amount,
        :discount_amount
      ])
    end

    create :ingest do
      primary?(true)
      upsert?(true)
      upsert_identity(:source_identity)

      accept([
        :tenant_id,
        :source_system,
        :source_id,
        :document_number,
        :subsidiary_id,
        :status,
        :currency,
        :total_amount,
        :subtotal,
        :tax_amount,
        :discount_amount,
        :issued_at,
        :metadata
      ])

      argument(:customer_id, :string)

      argument :approval_status, :atom do
        constraints(one_of: @approval_statuses)
      end

      change(fn changeset, _ctx ->
        tenant_id = Changeset.get_attribute(changeset, :tenant_id)
        raw_customer_id = Changeset.get_argument(changeset, :customer_id)
        resolved_id = CustomerResolver.resolve_customer_id(tenant_id, raw_customer_id)
        status = Changeset.get_attribute(changeset, :status)
        explicit_approval_status = Changeset.get_argument(changeset, :approval_status)

        approval_status =
          case explicit_approval_status || status do
            value when value in [:draft, "draft"] ->
              :draft

            value when value in [:pending_approval, "pending_approval"] ->
              :pending_approval

            value when value in [:rejected, "rejected"] ->
              :rejected

            value when value in [:void, :canceled, "void", "canceled"] ->
              :void

            value when value in [:approved, "approved"] or value in @statuses ->
              :approved

            nil ->
              :draft

            _ ->
              :approved
          end

        changeset
        |> Changeset.force_change_attribute(:customer_id, resolved_id)
        |> Changeset.force_change_attribute(:approval_status, approval_status)
      end)
    end
  end
end
