# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.InventoryAdjustment do
  @moduledoc """
  Embedded schema for validating inbound inventory adjustment payloads from external systems.

  Validates inventory adjustment data including adjustment account and date.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :adjustment_id,
      :source_id,
      :connection_id,
      :source_system,
      :document_number,
      :adjustment_account_id,
      :total_amount,
      :currency,
      :subsidiary_id,
      :status,
      :adjustment_date,
      :line_items,
      :lines,
      :metadata
    ],
    required: [:adjustment_id],
    default_source_from: :adjustment_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:adjustment_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:document_number, :string)
    field(:adjustment_account_id, :string)
    field(:total_amount, :string)
    field(:currency, :string)
    field(:subsidiary_id, :string)
    field(:status, :string)
    field(:adjustment_date, :date)
    field(:line_items, {:array, :map}, default: [])
    field(:lines, {:array, :map}, default: [])
    field(:metadata, :map)
  end
end
