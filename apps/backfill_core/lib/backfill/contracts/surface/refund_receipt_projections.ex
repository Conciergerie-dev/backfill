# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.RefundReceiptProjections do
  @moduledoc """
  Projection specs derived from the refund receipt surface contract.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.RefundReceipt, as: RefundReceiptContract

  @api_fields [
    :refund_id,
    :document_number,
    :subsidiary_id,
    :customer_id,
    :customer_name,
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
    :net_amount,
    :balance_transaction_id,
    :fee_amount,
    :fee_details,
    :source_currency,
    :settlement_currency,
    :exchange_rate,
    :document_date,
    :effective_date,
    :refund_date,
    :source_system,
    :dimensions,
    :source_metadata,
    :billing_address,
    :shipping_address,
    :billing_state,
    :billing_country_code,
    :lines,
    :metadata
  ]

  @create_input_fields Enum.reject(
                         @api_fields,
                         &(&1 in [:refund_id, :customer_name, :source_system, :source_metadata])
                       )

  def api do
    ProjectionSupport.object_projection(
      :refund_receipt_api,
      RefundReceiptContract,
      @api_fields,
      casing: :snake_case
    )
  end

  def list_view do
    ProjectionSupport.object_projection(
      :refund_receipt_list_view,
      RefundReceiptContract,
      [
        :refund_id,
        :document_number,
        :customer_name,
        :status,
        :reason,
        :currency,
        :total_amount,
        :net_amount,
        :refund_date,
        :source_system
      ]
    )
  end

  def create_input do
    ProjectionSupport.object_projection(
      :refund_receipt_create_input,
      RefundReceiptContract,
      @create_input_fields
    )
  end

  def create_input_schema do
    ProjectionSupport.create_input_json_schema(
      create_input(),
      drop_required: ["refund_id"]
    )
  end
end
