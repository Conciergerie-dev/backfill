# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.ItemReceipt do
  @moduledoc """
  Embedded schema for validating inbound item receipt payloads from external systems.

  Validates item receipt data including vendor, purchase order reference, and received date.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :receipt_id,
      :source_id,
      :connection_id,
      :source_system,
      :document_number,
      :vendor_id,
      :purchase_order_id,
      :total_amount,
      :currency,
      :subsidiary_id,
      :status,
      :received_date,
      :line_items,
      :lines,
      :metadata
    ],
    required: [:receipt_id],
    default_source_from: :receipt_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:receipt_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:document_number, :string)
    field(:vendor_id, :string)
    field(:purchase_order_id, :string)
    field(:total_amount, :string)
    field(:currency, :string)
    field(:subsidiary_id, :string)
    field(:status, :string)
    field(:received_date, :date)
    field(:line_items, {:array, :map}, default: [])
    field(:lines, {:array, :map}, default: [])
    field(:metadata, :map)
  end
end
