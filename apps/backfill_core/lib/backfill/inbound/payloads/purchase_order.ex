# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.PurchaseOrder do
  @moduledoc """
  Embedded schema for validating inbound purchase order payloads from external systems.

  Validates purchase order data including vendor, amount, currency, and expected date.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :po_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :document_number,
      :vendor_id,
      :status,
      :memo,
      :currency,
      :total_amount,
      :issued_at,
      :expected_date,
      :lines,
      :dimensions,
      :metadata
    ],
    required: [:po_id, :currency, :total_amount],
    default_source_from: :po_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:po_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:document_number, :string)
    field(:vendor_id, :string)
    field(:status, :string)
    field(:memo, :string)
    field(:currency, :string)
    # Decimal as string
    field(:total_amount, :string)
    field(:issued_at, :utc_datetime_usec)
    field(:expected_date, :date)
    field(:lines, {:array, :map}, default: [])
    field(:dimensions, :map, default: %{})
    field(:metadata, :map)
  end
end
