# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Payment do
  @moduledoc """
  Ash resource for customer payment canonical documents.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Finance,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Ash.Changeset
  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Canonical.PaymentMethodType
  alias Backfill.Resources.Finance.CustomerResolver

  postgres do
    table("finance_payments")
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
    attribute(:amount, :decimal, allow_nil?: false)
    attribute(:currency, :string, allow_nil?: false)

    attribute :status, :atom do
      constraints(one_of: [:pending, :completed, :failed, :refunded, :void])
      allow_nil?(false)
    end

    # Link to customer
    attribute(:customer_id, :uuid)
    # Link to invoice
    attribute(:invoice_id, :string)
    attribute(:payment_method, :string)
    attribute(:payment_method_type, :string)
    attribute(:occurred_at, :utc_datetime_usec)

    # Payout settlement
    # The payout this payment settled in
    attribute(:settlement_payout_id, :string)

    # Fee & tax extraction (9.6.1)
    # The Stripe balance transaction ID for this payment
    attribute(:balance_transaction_id, :string)
    # Fee charged by payment processor (e.g., Stripe fees)
    attribute(:fee_amount, :decimal)
    # Net amount after fees (amount - fee_amount)
    attribute(:net_amount, :decimal)
    # Tax amount if applicable
    attribute(:tax_amount, :decimal)
    # Detailed fee breakdown from Stripe
    # Example: [%{"amount" => 59, "currency" => "usd", "type" => "stripe_fee"}]
    attribute(:fee_details, {:array, :map}, default: [])

    # Payment method details for conditional mapping (9.6.1)
    # Contains type, brand, last4, funding, wallet, country for cards
    # Or bank_name, last4, account_type for bank transfers
    attribute(:payment_method_details, :map, default: %{})

    # Source metadata passthrough for conditional mapping rules
    attribute(:source_metadata, :map, default: %{})

    # GL account (bank/cash) where payment is deposited
    attribute(:deposit_account_id, :uuid)

    # Multicurrency support (9.6.1)
    # Currency the customer paid in (may differ from settlement)
    attribute(:source_currency, :string)
    # Currency the merchant receives (account's default currency)
    attribute(:settlement_currency, :string)
    # Exchange rate used for conversion (source_currency → settlement_currency)
    attribute(:exchange_rate, :decimal)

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
  end

  actions do
    defaults([:read, :destroy])

    update :update do
      primary?(true)
      require_atomic?(false)

      accept([
        :amount,
        :currency,
        :payment_method,
        :payment_method_type,
        :payment_method_details,
        :occurred_at,
        :customer_id,
        :invoice_id,
        :source_id,
        :subsidiary_id,
        :deposit_account_id,
        :metadata
      ])
    end

    update :complete do
      description("Mark a payment as completed (confirm)")
      require_atomic?(false)
      accept([])

      validate(fn changeset, _ctx ->
        case changeset.data.status do
          status when status in [:void, :refunded] ->
            {:error, field: :status, message: "cannot complete a #{status} payment"}

          _ ->
            :ok
        end
      end)

      change(fn changeset, _ctx ->
        Changeset.force_change_attribute(changeset, :status, :completed)
      end)
    end

    update :void do
      description("Void a payment")
      require_atomic?(false)

      accept([])

      validate(fn changeset, _ctx ->
        status = changeset.data.status

        if status == :void do
          {:error, field: :status, message: "payment is already voided"}
        else
          :ok
        end
      end)

      change(fn changeset, _ctx ->
        Changeset.force_change_attribute(changeset, :status, :void)
      end)

      change({Backfill.Changes.TombstoneAfterVoid, document_type: "payment"})
    end

    update :link_to_payout do
      accept([:settlement_payout_id])
    end

    create :ingest do
      description("Upsert canonical payment")

      accept([])

      argument(:tenant_id, :uuid, allow_nil?: false)
      argument(:canonical, :map, allow_nil?: false)

      upsert?(true)
      upsert_identity(:source_identity)

      change(fn changeset, _ctx ->
        tenant_id = Changeset.get_argument(changeset, :tenant_id)
        canonical = Changeset.get_argument(changeset, :canonical)

        canonical =
          case CanonicalDoc.get_field(canonical, :payload) do
            %{} = inner -> inner
            _ -> canonical
          end

        amount_value =
          CanonicalDoc.get_field(canonical, :amount) ||
            CanonicalDoc.get_field(canonical, :total_amount)

        currency_value =
          CanonicalDoc.get_field(canonical, :currency) ||
            CanonicalDoc.get_field(canonical, :source_currency)

        status_value =
          CanonicalDoc.get_field(canonical, :status) ||
            CanonicalDoc.get_field(canonical, :state)

        source_id_value =
          CanonicalDoc.get_field(canonical, :source_id) ||
            CanonicalDoc.get_field(canonical, :payment_id)

        fee_amount_value = CanonicalDoc.get_field(canonical, :fee_amount)
        net_amount_value = CanonicalDoc.get_field(canonical, :net_amount)
        tax_amount_value = CanonicalDoc.get_field(canonical, :tax_amount)
        exchange_rate_value = CanonicalDoc.get_field(canonical, :exchange_rate)

        attrs = %{
          tenant_id: tenant_id,
          connection_id: CanonicalDoc.get_field(canonical, :connection_id),
          source_system: CanonicalDoc.get_field(canonical, :source_system) || "api",
          source_id: source_id_value,
          subsidiary_id: CanonicalDoc.get_field(canonical, :subsidiary_id),
          amount:
            if(is_nil(amount_value), do: nil, else: CanonicalDoc.parse_decimal(amount_value)),
          currency: currency_value,
          status: status_value,
          customer_id:
            CustomerResolver.resolve_customer_id(
              tenant_id,
              CanonicalDoc.get_field(canonical, :customer_id)
            ),
          invoice_id: CanonicalDoc.get_field(canonical, :invoice_id),
          payment_method: CanonicalDoc.get_field(canonical, :payment_method),
          payment_method_type: PaymentMethodType.from_payload(canonical),
          occurred_at: CanonicalDoc.get_field(canonical, :occurred_at) || DateTime.utc_now(),
          # Payout settlement
          settlement_payout_id: CanonicalDoc.get_field(canonical, :settlement_payout_id),
          # Fee & tax fields (9.6.1)
          balance_transaction_id: CanonicalDoc.get_field(canonical, :balance_transaction_id),
          fee_amount:
            if(is_nil(fee_amount_value),
              do: nil,
              else: CanonicalDoc.parse_decimal(fee_amount_value)
            ),
          net_amount:
            if(is_nil(net_amount_value),
              do: nil,
              else: CanonicalDoc.parse_decimal(net_amount_value)
            ),
          tax_amount:
            if(is_nil(tax_amount_value),
              do: nil,
              else: CanonicalDoc.parse_decimal(tax_amount_value)
            ),
          fee_details: CanonicalDoc.get_field(canonical, :fee_details) || [],
          # Payment method details and source metadata (9.6.1)
          payment_method_details:
            CanonicalDoc.get_field(canonical, :payment_method_details) || %{},
          source_metadata: CanonicalDoc.get_field(canonical, :source_metadata) || %{},
          # Multicurrency support (9.6.1)
          source_currency: CanonicalDoc.get_field(canonical, :source_currency),
          settlement_currency: CanonicalDoc.get_field(canonical, :settlement_currency),
          exchange_rate:
            if(
              is_nil(exchange_rate_value),
              do: nil,
              else: CanonicalDoc.parse_decimal(exchange_rate_value)
            ),
          # GL account for deposit (supports both field names)
          deposit_account_id:
            CanonicalDoc.get_field(canonical, :deposit_account_id) ||
              CanonicalDoc.get_field(canonical, :deposit_to_account_id),
          # Destination IDs are stored in metadata, not as separate attributes
          metadata: CanonicalDoc.get_field(canonical, :metadata) || %{}
        }

        Enum.reduce(attrs, changeset, fn {field, value}, acc ->
          Changeset.force_change_attribute(acc, field, value)
        end)
      end)
    end
  end
end
