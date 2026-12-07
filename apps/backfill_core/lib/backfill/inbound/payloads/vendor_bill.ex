# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.VendorBill do
  @moduledoc """
  Embedded schema for validating inbound vendor bill payloads from external systems.

  Validates vendor bill data including amount, currency, bill date, and due date.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :bill_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :vendor_id,
      :document_number,
      :status,
      :approval_status,
      :payment_status,
      :submitted_at,
      :approved_at,
      :approved_by,
      :memo,
      :currency,
      :total_amount,
      :subtotal,
      :tax_amount,
      :discount_amount,
      :amount_paid,
      :amount_remaining,
      :document_date,
      :effective_date,
      :bill_date,
      :due_date,
      :paid_date,
      :purchase_order_id,
      :is_1099_eligible,
      :form_1099_type,
      :billing_address,
      :shipping_address,
      :billing_state,
      :billing_country_code,
      :lines,
      :dimensions,
      :metadata
    ],
    required: [:bill_id, :vendor_id, :currency, :total_amount],
    default_source_from: :bill_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:bill_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:vendor_id, :string)
    field(:document_number, :string)
    field(:status, :string)
    field(:approval_status, :string)
    field(:payment_status, :string)
    field(:submitted_at, :utc_datetime_usec)
    field(:approved_at, :utc_datetime_usec)
    field(:approved_by, :string)
    field(:memo, :string)
    field(:currency, :string)
    # Decimal as string
    field(:total_amount, :string)
    field(:subtotal, :string)
    field(:tax_amount, :string)
    field(:discount_amount, :string)
    field(:amount_paid, :string)
    field(:amount_remaining, :string)
    field(:document_date, :date)
    field(:effective_date, :date)
    field(:bill_date, :date)
    field(:due_date, :date)
    field(:paid_date, :date)
    field(:purchase_order_id, :string)
    field(:is_1099_eligible, :boolean, default: false)
    field(:form_1099_type, :string)
    field(:billing_address, :map)
    field(:shipping_address, :map)
    field(:billing_state, :string)
    field(:billing_country_code, :string)
    field(:lines, {:array, :map}, default: [])
    field(:dimensions, :map, default: %{})
    field(:metadata, :map)
  end
end
