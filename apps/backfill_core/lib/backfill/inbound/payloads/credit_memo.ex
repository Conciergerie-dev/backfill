# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.CreditMemo do
  @moduledoc """
  Embedded schema for validating inbound credit memo payloads from external systems.

  Validates customer credit memo data including amount, currency, and related invoice.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :memo_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :document_number,
      :customer_id,
      :invoice_id,
      :applied_document_currency,
      :status,
      :approval_status,
      :application_status,
      :submitted_at,
      :approved_at,
      :approved_by,
      :reason_code,
      :memo,
      :currency,
      :total_amount,
      :subtotal,
      :tax_amount,
      :discount_amount,
      :amount_applied,
      :amount_remaining,
      :document_date,
      :effective_date,
      :issued_at,
      :applied_at,
      :refunded_at,
      :billing_address,
      :shipping_address,
      :billing_state,
      :billing_country_code,
      :lines,
      :dimensions,
      :metadata
    ],
    required: [:memo_id, :currency, :total_amount],
    default_source_from: :memo_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:memo_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:document_number, :string)
    field(:customer_id, :string)
    field(:invoice_id, :string)
    field(:applied_document_currency, :string)
    field(:status, :string)
    field(:approval_status, :string)
    field(:application_status, :string)
    field(:submitted_at, :utc_datetime_usec)
    field(:approved_at, :utc_datetime_usec)
    field(:approved_by, :string)
    field(:reason_code, :string)
    field(:memo, :string)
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
    field(:issued_at, :utc_datetime_usec)
    field(:applied_at, :utc_datetime_usec)
    field(:refunded_at, :utc_datetime_usec)
    field(:billing_address, :map)
    field(:shipping_address, :map)
    field(:billing_state, :string)
    field(:billing_country_code, :string)
    field(:dimensions, :map, default: %{})
    field(:metadata, :map)
    field(:lines, {:array, :map})
  end
end
