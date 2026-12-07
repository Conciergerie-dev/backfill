# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.RefundReceipt do
  @moduledoc """
  Ash resource for refund receipt canonical documents.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Procurement,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Ash.Changeset
  alias Backfill.Resources.Finance.CustomerResolver

  postgres do
    table("finance_refund_receipts")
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
    # Reference to Finance.Payment source_id (the payment being refunded)
    attribute(:payment_id, :string)
    # Reference to the charge if different from payment_intent
    attribute(:charge_id, :string)
    # full, partial
    attribute :status, :atom do
      constraints(one_of: [:pending, :succeeded, :failed, :canceled])
      default(:succeeded)
      allow_nil?(false)
    end

    # reason: duplicate, fraudulent, requested_by_customer
    attribute(:reason, :string)
    attribute(:currency, :string, allow_nil?: false)
    attribute(:total_amount, :decimal, allow_nil?: false)
    attribute(:subtotal, :decimal)
    attribute(:tax_amount, :decimal)
    attribute(:discount_amount, :decimal)
    attribute(:document_date, :date)
    attribute(:effective_date, :date)
    attribute(:refund_date, :utc_datetime_usec)

    # Fee & tax extraction (9.6.1)
    # The Stripe balance transaction ID for this refund
    attribute(:balance_transaction_id, :string)
    # Fee adjustment (typically negative for refunds - Stripe refunds the fee)
    attribute(:fee_amount, :decimal)
    # Net amount (typically negative for refunds)
    attribute(:net_amount, :decimal)
    # Detailed fee breakdown from Stripe
    attribute(:fee_details, {:array, :map}, default: [])

    # Multicurrency support (9.6.1)
    attribute(:source_currency, :string)
    attribute(:settlement_currency, :string)
    attribute(:exchange_rate, :decimal)

    # Source metadata passthrough for conditional mapping
    attribute(:source_metadata, :map, default: %{})

    attribute(:metadata, :map, default: %{})

    # Address snapshots (immutable at transaction time)
    attribute(:billing_address, :map)
    attribute(:shipping_address, :map)
    attribute(:billing_state, :string)
    attribute(:billing_country_code, :string)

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
        :payment_id,
        :charge_id,
        :status,
        :reason,
        :currency,
        :total_amount,
        :subtotal,
        :tax_amount,
        :discount_amount,
        :document_date,
        :effective_date,
        :refund_date,
        :balance_transaction_id,
        :fee_amount,
        :net_amount,
        :fee_details,
        :source_currency,
        :settlement_currency,
        :exchange_rate,
        :source_metadata,
        :metadata,
        :billing_address,
        :shipping_address,
        :billing_state,
        :billing_country_code
      ])

      change(fn changeset, _ctx ->
        refund_date = Changeset.get_attribute(changeset, :refund_date)

        document_date =
          Changeset.get_attribute(changeset, :document_date) ||
            case refund_date do
              %DateTime{} = dt -> DateTime.to_date(dt)
              %Date{} = date -> date
              _ -> nil
            end

        effective_date = Changeset.get_attribute(changeset, :effective_date) || document_date

        changeset
        |> Changeset.force_change_attribute(:document_date, document_date)
        |> Changeset.force_change_attribute(:effective_date, effective_date)
      end)
    end

    update :backfill_rollups do
      description("Backfill persisted refund receipt rollup fields from reconciled totals")
      require_atomic?(false)

      accept([
        :subtotal,
        :tax_amount,
        :discount_amount
      ])
    end

    update :transition_status do
      accept([:status])
    end

    update :void do
      description("Cancel a refund receipt")
      require_atomic?(false)

      accept([])

      validate(fn changeset, _ctx ->
        if changeset.data.status == :canceled do
          {:error, field: :status, message: "refund receipt is already canceled"}
        else
          :ok
        end
      end)

      change(fn changeset, _ctx ->
        Changeset.force_change_attribute(changeset, :status, :canceled)
      end)

      change({Backfill.Changes.TombstoneAfterVoid, document_type: "refund_receipt"})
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
        :document_number,
        :subsidiary_id,
        :payment_id,
        :charge_id,
        :status,
        :reason,
        :currency,
        :total_amount,
        :subtotal,
        :tax_amount,
        :discount_amount,
        :document_date,
        :effective_date,
        :refund_date,
        # Fee & tax extraction (9.6.1)
        :balance_transaction_id,
        :fee_amount,
        :net_amount,
        :fee_details,
        # Multicurrency support (9.6.1)
        :source_currency,
        :settlement_currency,
        :exchange_rate,
        :source_metadata,
        :metadata,
        :billing_address,
        :shipping_address,
        :billing_state,
        :billing_country_code
      ])

      argument(:customer_id, :string)

      change(fn changeset, _ctx ->
        tenant_id = Changeset.get_attribute(changeset, :tenant_id)
        raw_customer_id = Changeset.get_argument(changeset, :customer_id)
        resolved_id = CustomerResolver.resolve_customer_id(tenant_id, raw_customer_id)

        refund_date = Changeset.get_attribute(changeset, :refund_date)

        document_date =
          Changeset.get_attribute(changeset, :document_date) ||
            case refund_date do
              %DateTime{} = dt -> DateTime.to_date(dt)
              %Date{} = date -> date
              _ -> nil
            end

        effective_date = Changeset.get_attribute(changeset, :effective_date) || document_date

        changeset
        |> Changeset.force_change_attribute(:customer_id, resolved_id)
        |> Changeset.force_change_attribute(:document_date, document_date)
        |> Changeset.force_change_attribute(:effective_date, effective_date)
      end)

      change(fn changeset, _ctx ->
        Changeset.after_action(changeset, fn action_changeset, record ->
          unless action_changeset.context[:provenance_refund_receipt_writer?] do
            snapshot_address(record)
          end

          {:ok, record}
        end)
      end)
    end
  end

  defp snapshot_address(%{customer_id: nil}), do: :ok

  defp snapshot_address(doc) do
    attrs =
      Backfill.Addresses.Snapshot.attrs_for(doc.tenant_id, "customer", doc.customer_id)

    if map_size(attrs) == 0 do
      :ok
    else
      doc
      |> Ash.Changeset.for_update(:update, attrs)
      |> Ash.update!(authorize?: false, tenant: doc.tenant_id)
    end
  end
end
