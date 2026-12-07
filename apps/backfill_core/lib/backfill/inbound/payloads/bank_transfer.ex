# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.BankTransfer do
  @moduledoc """
  Embedded schema for validating inbound bank transfer payloads from external systems.

  Validates bank transfer data including amount, currency, transfer date,
  and from/to account references.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :transfer_id,
      :source_id,
      :source_system,
      :connection_id,
      :subsidiary_id,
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
      :from_account_id,
      :to_account_id,
      :status,
      :metadata
    ],
    required: [:transfer_id, :amount, :currency, :transfer_date, :from_account_id, :to_account_id],
    default_source_from: :transfer_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:transfer_id, :string)
    field(:source_id, :string)
    field(:source_system, :string)
    field(:connection_id, :string)
    field(:subsidiary_id, :string)
    field(:transfer_number, :string)
    # Decimal as string
    field(:amount, :string)
    field(:currency, :string)
    field(:destination_amount, :string)
    field(:destination_currency, :string)
    field(:exchange_rate, :decimal)
    field(:residual_account_id, :string)
    field(:residual_type, :string)
    field(:transfer_date, :date)
    field(:memo, :string)
    field(:from_account_id, :string)
    field(:to_account_id, :string)
    field(:status, :string)
    field(:metadata, :map)
  end
end
