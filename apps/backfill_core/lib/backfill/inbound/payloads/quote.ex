# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Quote do
  @moduledoc """
  Embedded schema for validating inbound quote payloads from external systems.

  Validates customer quote data including amount, currency, and expiration date.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :quote_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :document_number,
      :customer_id,
      :status,
      :approval_status,
      :memo,
      :currency,
      :total_amount,
      :issued_at,
      :expires_at,
      :lines,
      :dimensions,
      :metadata
    ],
    required: [:quote_id, :currency, :total_amount],
    default_source_from: :quote_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:quote_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:document_number, :string)
    field(:customer_id, :string)
    field(:status, :string)
    field(:approval_status, :string)
    field(:memo, :string)
    field(:currency, :string)
    # Decimal as string
    field(:total_amount, :string)
    field(:issued_at, :utc_datetime_usec)
    field(:expires_at, :utc_datetime_usec)
    field(:lines, {:array, :map}, default: [])
    field(:dimensions, :map, default: %{})
    field(:metadata, :map)
  end
end
