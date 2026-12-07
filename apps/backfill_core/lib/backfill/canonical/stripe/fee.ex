# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.Fee do
  @moduledoc """
  Canonical representation for Stripe fees.

  Represents non-payment fees from Stripe such as:
  - Billing fees (subscription to Stripe products)
  - Terminal hardware fees
  - Radar fraud protection fees
  - Atlas incorporation fees
  - Sigma analytics fees
  - Other platform fees

  These fees appear as balance transactions but don't have a primary
  charge or refund source document.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  defstruct [
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :fee_type,
    :amount,
    :currency,
    :status,
    :description,
    :reporting_category,
    :balance_transaction_id,
    :payout_id,
    # Multicurrency support
    :source_currency,
    :settlement_currency,
    :exchange_rate,
    :created_at,
    :source_metadata,
    :metadata
  ]

  @doc """
  Transforms a validated payload into the canonical fee representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload[:id],
      source_id: payload[:stripe_fee_id] || payload[:source_id],
      source_system: payload[:source_system] || "stripe",
      connection_id: payload[:connection_id],
      fee_type: payload[:fee_type],
      amount: CanonicalDoc.parse_decimal(payload[:amount]),
      currency: payload[:currency],
      status: payload[:status] || "pending",
      description: payload[:description],
      reporting_category: payload[:reporting_category],
      balance_transaction_id: payload[:balance_transaction_id],
      payout_id: payload[:payout_id],
      source_currency: payload[:source_currency],
      settlement_currency: payload[:settlement_currency],
      exchange_rate: CanonicalDoc.parse_decimal(payload[:exchange_rate]),
      created_at: payload[:created_at] || DateTime.utc_now(),
      source_metadata: payload[:source_metadata] || %{},
      metadata: payload[:metadata] || %{}
    }
  end

  @doc """
  Converts the canonical struct into a deeply string-keyed, serialization friendly map.
  """
  def to_map(%__MODULE__{} = canonical) do
    CanonicalDoc.to_serializable_map(canonical)
  end
end
