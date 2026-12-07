# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.BillPayment do
  @moduledoc """
  Ash resource for vendor bill payment canonical documents.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Procurement,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("finance_bill_payments")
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
    attribute(:subsidiary_id, :string)
    # Reference to Finance.Vendor source_id
    attribute(:vendor_id, :string, allow_nil?: false)
    # Reference to Finance.VendorBill source_id
    attribute(:bill_id, :string)
    attribute(:payment_number, :string)
    attribute(:amount, :decimal, allow_nil?: false)
    attribute(:currency, :string, allow_nil?: false)
    attribute(:payment_date, :date)
    attribute(:payment_method, :string)
    attribute(:payment_account_id, :uuid)
    attribute(:payment_method_type, :string)
    attribute(:payment_method_details, :map, default: %{}, allow_nil?: false)
    attribute(:is_1099_eligible, :boolean, allow_nil?: false, default: false)
    attribute(:form_1099_type, :string)

    attribute :approval_status, :atom do
      constraints(one_of: [:draft, :pending_approval, :approved, :rejected, :void])
      default(:approved)
      allow_nil?(false)
    end

    attribute :status, :atom do
      constraints(one_of: [:pending, :completed, :void])
      default(:completed)
      allow_nil?(false)
    end

    attribute(:metadata, :map, default: %{})
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    # With attribute-based multitenancy, tenant_id must be in the identity
    # because AshPostgres adds it to the ON CONFLICT clause
    identity(:source_identity, [:tenant_id, :connection_id, :source_system, :source_id],
      nils_distinct?: false
    )
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :destroy])

    update :update do
      require_atomic?(false)

      accept([
        :subsidiary_id,
        :vendor_id,
        :bill_id,
        :payment_number,
        :amount,
        :currency,
        :payment_date,
        :payment_method,
        :payment_account_id,
        :payment_method_type,
        :payment_method_details,
        :is_1099_eligible,
        :form_1099_type,
        :approval_status,
        :status,
        :metadata
      ])
    end

    update :void do
      description("Void a bill payment")
      require_atomic?(false)

      accept([])

      validate(fn changeset, _ctx ->
        if changeset.data.status == :void do
          {:error, field: :status, message: "bill payment is already voided"}
        else
          :ok
        end
      end)

      change(fn changeset, _ctx ->
        changeset
        |> Ash.Changeset.force_change_attribute(:status, :void)
        |> Ash.Changeset.force_change_attribute(:approval_status, :void)
      end)

      change({Backfill.Changes.TombstoneAfterVoid, document_type: "bill_payment"})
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
        :vendor_id,
        :bill_id,
        :payment_number,
        :amount,
        :currency,
        :payment_date,
        :payment_method,
        :payment_account_id,
        :payment_method_type,
        :payment_method_details,
        :is_1099_eligible,
        :form_1099_type,
        :approval_status,
        :status,
        :metadata
      ])
    end
  end
end
