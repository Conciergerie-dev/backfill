# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.PayoutReversal do
  @moduledoc """
  Canonical representation for payout reversals.

  Represents funds returned to balance when a payout fails or is canceled.
  These create balance_transactions with type payout_cancel or payout_failure.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  defstruct [
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :amount,
    :currency,
    :reversal_type,
    :status,
    :description,
    :failure_code,
    :failure_message,
    # Link to original payout
    :original_payout_id,
    :original_payout_source_id,
    :subsequent_payout_id,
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
  Transforms a validated payload into the canonical payout reversal representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload[:id],
      source_id: payload[:payout_reversal_id] || payload[:source_id],
      source_system: payload[:source_system] || "stripe",
      connection_id: payload[:connection_id],
      amount: CanonicalDoc.parse_decimal(payload[:amount]),
      currency: payload[:currency],
      reversal_type: payload[:reversal_type],
      status: payload[:status] || "completed",
      description: payload[:description],
      failure_code: payload[:failure_code],
      failure_message: payload[:failure_message],
      original_payout_id: payload[:original_payout_id],
      original_payout_source_id: payload[:original_payout_source_id],
      subsequent_payout_id: payload[:subsequent_payout_id],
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
