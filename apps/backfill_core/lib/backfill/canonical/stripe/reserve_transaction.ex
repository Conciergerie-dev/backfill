# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.ReserveTransaction do
  @moduledoc """
  Canonical representation for balance reserve transactions.

  Represents holds and releases of funds in Stripe's reserve system.
  Negative amounts indicate funds held in reserve, positive amounts
  indicate funds released from reserve.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  defstruct [
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :amount,
    :currency,
    :reserve_type,
    :status,
    :description,
    :reason,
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
  Transforms a validated payload into the canonical reserve transaction representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload[:id],
      source_id: payload[:reserve_transaction_id] || payload[:source_id],
      source_system: payload[:source_system] || "stripe",
      connection_id: payload[:connection_id],
      amount: CanonicalDoc.parse_decimal(payload[:amount]),
      currency: payload[:currency],
      reserve_type: payload[:reserve_type],
      status: payload[:status] || "completed",
      description: payload[:description],
      reason: payload[:reason],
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
