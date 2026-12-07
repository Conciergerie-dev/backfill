# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.RefundReceipt do
  @moduledoc """
  Embedded schema for validating inbound refund receipt payloads from external systems.

  Validates customer refund data including amount, currency, and refund date.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :refund_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :document_number,
      :customer_id,
      :payment_id,
      :original_payment_currency,
      :charge_id,
      :deposit_to_account_id,
      :credit_memo_id,
      :status,
      :reason,
      :memo,
      :refund_method,
      :currency,
      :total_amount,
      :subtotal,
      :tax_amount,
      :discount_amount,
      :document_date,
      :effective_date,
      :refund_date,
      :balance_transaction_id,
      :fee_amount,
      :net_amount,
      :fee_details,
      :source_currency,
      :settlement_currency,
      :exchange_rate,
      :line_items,
      :lines,
      :dimensions,
      :source_metadata,
      :billing_address,
      :shipping_address,
      :billing_state,
      :billing_country_code,
      :metadata
    ],
    required: [:refund_id, :currency, :total_amount],
    default_source_from: :refund_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:refund_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:document_number, :string)
    field(:customer_id, :string)
    field(:payment_id, :string)
    field(:original_payment_currency, :string)
    field(:charge_id, :string)
    field(:deposit_to_account_id, :string)
    field(:credit_memo_id, :string)
    field(:status, :string)
    field(:reason, :string)
    field(:memo, :string)
    field(:refund_method, :string)
    field(:currency, :string)
    # Decimal as string
    field(:total_amount, :string)
    field(:subtotal, :decimal)
    field(:tax_amount, :decimal)
    field(:discount_amount, :decimal)
    field(:document_date, :date)
    field(:effective_date, :date)
    field(:refund_date, :utc_datetime)
    field(:balance_transaction_id, :string)
    field(:fee_amount, :decimal)
    field(:net_amount, :decimal)
    field(:fee_details, {:array, :map}, default: [])
    field(:source_currency, :string)
    field(:settlement_currency, :string)
    field(:exchange_rate, :decimal)
    field(:line_items, {:array, :map}, default: [])
    field(:lines, {:array, :map}, default: [])
    field(:dimensions, :map, default: %{})
    field(:source_metadata, :map, default: %{})
    field(:billing_address, :map)
    field(:shipping_address, :map)
    field(:billing_state, :string)
    field(:billing_country_code, :string)
    field(:metadata, :map)
  end
end
