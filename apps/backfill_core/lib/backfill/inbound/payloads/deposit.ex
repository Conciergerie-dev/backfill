# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Deposit do
  @moduledoc """
  Embedded schema for validating inbound deposit payloads from external systems.

  Validates deposit data including amount, currency, deposit date,
  bank account, and line items (individual payments composing the deposit).
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :deposit_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :document_number,
      :status,
      :currency,
      :total_amount,
      :deposit_date,
      :memo,
      :deposit_to_account_id,
      :deposit_to_account_code,
      :cashback_amount,
      :cashback_account_id,
      :cashback_memo,
      :line_items,
      :lines,
      :metadata
    ],
    required: [:deposit_id, :currency, :total_amount],
    default_source_from: :deposit_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:deposit_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:document_number, :string)
    field(:status, :string)
    field(:currency, :string)
    # Decimal as string
    field(:total_amount, :string)
    field(:deposit_date, :date)
    field(:memo, :string)
    field(:deposit_to_account_id, :string)
    field(:deposit_to_account_code, :string)
    # Decimal as string
    field(:cashback_amount, :string)
    field(:cashback_account_id, :string)
    field(:cashback_memo, :string)
    field(:line_items, {:array, :map}, default: [])
    field(:lines, {:array, :map}, default: [])
    field(:metadata, :map)
  end
end
