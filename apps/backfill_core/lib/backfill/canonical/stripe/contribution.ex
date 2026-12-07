# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Stripe.Contribution do
  @moduledoc """
  Canonical representation for contributions/donations.

  Represents Stripe Climate donations and other charitable contributions
  that appear as balance transactions.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc

  defstruct [
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :amount,
    :currency,
    :program,
    :status,
    :description,
    # Climate-specific fields
    :metric_tons,
    :delivery_year,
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
  Transforms a validated payload into the canonical contribution representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload[:id],
      source_id: payload[:contribution_id] || payload[:source_id],
      source_system: payload[:source_system] || "stripe",
      connection_id: payload[:connection_id],
      amount: CanonicalDoc.parse_decimal(payload[:amount]),
      currency: payload[:currency],
      program: payload[:program] || "climate",
      status: payload[:status] || "completed",
      description: payload[:description],
      metric_tons: CanonicalDoc.parse_decimal(payload[:metric_tons]),
      delivery_year: payload[:delivery_year],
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
