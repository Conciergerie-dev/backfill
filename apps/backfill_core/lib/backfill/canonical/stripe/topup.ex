# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.Topup do
  @moduledoc """
  Canonical representation for balance topups.

  Represents funds added to a Stripe balance from an external source
  such as a bank account via ACH credit transfer.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  defstruct [
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :amount,
    :currency,
    :status,
    :description,
    :expected_availability_date,
    :source_type,
    :balance_transaction_id,
    :payout_id,
    :failure_code,
    :failure_message,
    # Multicurrency support
    :source_currency,
    :settlement_currency,
    :exchange_rate,
    :created_at,
    :source_metadata,
    :metadata
  ]

  @doc """
  Transforms a validated payload into the canonical topup representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload[:id],
      source_id: payload[:topup_id] || payload[:source_id],
      source_system: payload[:source_system] || "stripe",
      connection_id: payload[:connection_id],
      amount: CanonicalDoc.parse_decimal(payload[:amount]),
      currency: payload[:currency],
      status: payload[:status] || "pending",
      description: payload[:description],
      expected_availability_date: payload[:expected_availability_date],
      source_type: payload[:source_type],
      balance_transaction_id: payload[:balance_transaction_id],
      payout_id: payload[:payout_id],
      failure_code: payload[:failure_code],
      failure_message: payload[:failure_message],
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
