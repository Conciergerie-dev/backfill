# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.VendorCredit do
  @moduledoc """
  Embedded schema for validating inbound vendor credit payloads from external systems.

  Validates vendor credit data including amount, currency, and credit date.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :credit_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :document_number,
      :vendor_id,
      :vendor_name,
      :bill_id,
      :applied_document_currency,
      :status,
      :approval_status,
      :application_status,
      :submitted_at,
      :approved_at,
      :approved_by,
      :memo,
      :description,
      :currency,
      :total_amount,
      :subtotal,
      :tax_amount,
      :discount_amount,
      :amount_applied,
      :amount_remaining,
      :document_date,
      :effective_date,
      :credit_date,
      :billing_address,
      :shipping_address,
      :billing_state,
      :billing_country_code,
      :lines,
      :dimensions,
      :metadata
    ],
    required: [:credit_id, :currency, :total_amount],
    default_source_from: :credit_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:credit_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:document_number, :string)
    field(:vendor_id, :string)
    field(:vendor_name, :string)
    field(:bill_id, :string)
    field(:applied_document_currency, :string)
    field(:status, :string)
    field(:approval_status, :string)
    field(:application_status, :string)
    field(:submitted_at, :utc_datetime_usec)
    field(:approved_at, :utc_datetime_usec)
    field(:approved_by, :string)
    field(:memo, :string)
    field(:description, :string)
    field(:currency, :string)
    # Decimal as string
    field(:total_amount, :string)
    field(:subtotal, :string)
    field(:tax_amount, :string)
    field(:discount_amount, :string)
    field(:amount_applied, :string)
    field(:amount_remaining, :string)
    field(:document_date, :date)
    field(:effective_date, :date)
    field(:credit_date, :date)
    field(:billing_address, :map)
    field(:shipping_address, :map)
    field(:billing_state, :string)
    field(:billing_country_code, :string)
    field(:lines, {:array, :map}, default: [])
    field(:dimensions, :map, default: %{})
    field(:metadata, :map)
  end
end
