# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.SalesOrder do
  @moduledoc """
  Embedded schema for validating inbound sales order payloads from external systems.

  Validates customer sales order data including amount, currency, and issued date.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :order_id,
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
      :lines,
      :metadata
    ],
    required: [:order_id, :currency, :total_amount],
    default_source_from: :order_id

  @statuses ~w(draft open partially_fulfilled fulfilled partially_invoiced invoiced closed canceled void)
  @approval_statuses ~w(draft pending_approval approved rejected void)

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:order_id, :string)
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
    field(:lines, {:array, :map}, default: [])
    field(:metadata, :map)
  end

  def after_base_changeset(changeset) do
    changeset
    |> validate_inclusion(:status, @statuses)
    |> validate_inclusion(:approval_status, @approval_statuses)
  end
end
