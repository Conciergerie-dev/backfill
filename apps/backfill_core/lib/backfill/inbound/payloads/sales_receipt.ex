# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.SalesReceipt do
  @moduledoc """
  Embedded schema for validating inbound sales receipt payloads from external systems.

  Validates customer sales receipt data including amount, currency, and receipt date.
  """
  use Ecto.Schema

  @authored_totals_error "totals are computed by Backfill and cannot be set by the caller"

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :receipt_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :receipt_number,
      :document_number,
      :customer_id,
      :customer_name,
      :status,
      :approval_status,
      :submitted_at,
      :approved_at,
      :approved_by,
      :currency,
      :amount,
      :total_amount,
      :subtotal,
      :tax_amount,
      :discount_amount,
      :payment_method,
      :document_date,
      :effective_date,
      :receipt_date,
      :sales_rep_id,
      :ship_method,
      :category,
      :revenue_account_id,
      :revenue_account_code,
      :deposit_to_account_id,
      :deposit_to_account_code,
      :bank_transaction_id,
      :location_id,
      :register_id,
      :memo,
      :line_items,
      :lines,
      :dimensions,
      :metadata
    ],
    required: [:receipt_id, :currency, :total_amount],
    default_source_from: :receipt_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:receipt_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:receipt_number, :string)
    field(:document_number, :string)
    field(:customer_id, :string)
    field(:customer_name, :string)
    field(:status, :string)
    field(:approval_status, :string)
    field(:submitted_at, :utc_datetime_usec)
    field(:approved_at, :utc_datetime_usec)
    field(:approved_by, :string)
    field(:currency, :string)
    field(:amount, :string)
    # Decimal as string
    field(:total_amount, :string)
    field(:subtotal, :string)
    field(:tax_amount, :string)
    field(:discount_amount, :string)
    field(:payment_method, :string)
    field(:document_date, :date)
    field(:effective_date, :date)
    field(:receipt_date, :date)
    field(:sales_rep_id, :string)
    field(:ship_method, :string)
    field(:category, :string)
    field(:revenue_account_id, :string)
    field(:revenue_account_code, :string)
    field(:deposit_to_account_id, :string)
    field(:deposit_to_account_code, :string)
    field(:bank_transaction_id, :string)
    field(:location_id, :string)
    field(:register_id, :string)
    field(:memo, :string)
    field(:line_items, {:array, :map}, default: [])
    field(:lines, {:array, :map}, default: [])
    field(:dimensions, :map, default: %{})
    field(:metadata, :map)
  end

  def validate(params) when is_map(params) do
    if authored_totals?(params) do
      {:error, {:invalid_payload, %{totals: [@authored_totals_error]}}}
    else
      super(params)
    end
  end

  def validate(params), do: super(params)

  def after_base_changeset(changeset) do
    if authored_totals?(changeset.params) do
      add_error(changeset, :totals, @authored_totals_error)
    else
      changeset
    end
  end

  defp authored_totals?(params) when is_map(params) do
    Map.has_key?(params, "totals") or Map.has_key?(params, :totals)
  end

  defp authored_totals?(_), do: false
end
