# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.BankTransfer do
  @moduledoc """
  Canonical representation for bank transfers.

  Bank transfers move funds between two accounts within the same entity.
  No line items — the transfer is a single amount between two accounts.
  """

  alias Backfill.Canonical.Document, as: CanonicalDoc
  alias Backfill.Money.Currency

  defstruct [
    # Identity fields
    :id,
    :source_id,
    :source_system,
    :connection_id,
    :subsidiary_id,

    # Transfer details
    :transfer_number,
    :amount,
    :currency,
    :destination_amount,
    :destination_currency,
    :exchange_rate,
    :residual_account_id,
    :residual_type,
    :transfer_date,
    :memo,

    # Account references
    :from_account_id,
    :to_account_id,

    # Status
    :status,

    # Metadata
    metadata: %{}
  ]

  @type t :: %__MODULE__{
          id: String.t() | nil,
          source_id: String.t() | nil,
          source_system: String.t() | nil,
          connection_id: String.t() | nil,
          subsidiary_id: String.t() | nil,
          transfer_number: String.t() | nil,
          amount: Decimal.t() | nil,
          currency: String.t() | nil,
          destination_amount: Decimal.t() | nil,
          destination_currency: String.t() | nil,
          exchange_rate: Decimal.t() | nil,
          residual_account_id: String.t() | nil,
          residual_type: String.t() | nil,
          transfer_date: Date.t() | nil,
          memo: String.t() | nil,
          from_account_id: String.t() | nil,
          to_account_id: String.t() | nil,
          status: String.t() | nil,
          metadata: map()
        }

  @doc """
  Transforms a validated payload struct into the canonical bank transfer representation.
  """
  def from_payload(payload) do
    %__MODULE__{
      id: payload.id,
      source_id: payload.source_id,
      source_system: payload.source_system || "api",
      connection_id: Map.get(payload, :connection_id),
      subsidiary_id: Map.get(payload, :subsidiary_id),
      transfer_number: Map.get(payload, :transfer_number),
      amount: CanonicalDoc.parse_decimal(payload.amount),
      currency: Currency.normalize_code!(payload.currency),
      destination_amount: CanonicalDoc.parse_decimal(payload.destination_amount),
      destination_currency:
        if(payload.destination_currency,
          do: Currency.normalize_code!(payload.destination_currency)
        ),
      exchange_rate: CanonicalDoc.parse_decimal(payload.exchange_rate),
      residual_account_id: payload.residual_account_id,
      residual_type: payload.residual_type,
      transfer_date: payload.transfer_date,
      memo: Map.get(payload, :memo),
      from_account_id: payload.from_account_id,
      to_account_id: payload.to_account_id,
      status: payload.status || "draft",
      metadata: payload.metadata || %{}
    }
  end

  @doc """
  Converts the canonical struct into a deeply string-keyed, serialization friendly map.
  """
  def to_map(%__MODULE__{} = canonical) do
    CanonicalDoc.to_serializable_map(canonical)
  end
end
