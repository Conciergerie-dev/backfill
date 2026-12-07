# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.Adjustment do
  @moduledoc """
  Canonical representation for manual balance adjustments.

  Represents manual adjustments made to a Stripe balance, which can be
  positive or negative amounts.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  defstruct [
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :amount,
    :currency,
    :adjustment_type,
    :status,
    :description,
    :reason,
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
  Transforms a validated payload into the canonical adjustment representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload[:id],
      source_id: payload[:adjustment_id] || payload[:source_id],
      source_system: payload[:source_system] || "stripe",
      connection_id: payload[:connection_id],
      amount: CanonicalDoc.parse_decimal(payload[:amount]),
      currency: payload[:currency],
      adjustment_type: payload[:adjustment_type],
      status: payload[:status] || "pending",
      description: payload[:description],
      reason: payload[:reason],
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
