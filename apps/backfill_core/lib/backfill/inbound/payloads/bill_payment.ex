# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.BillPayment do
  @moduledoc """
  Embedded schema for validating inbound bill payment payloads from external systems.

  Validates vendor bill payment data including amount, currency, and payment method.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :payment_id,
      :source_id,
      :connection_id,
      :source_system,
      :subsidiary_id,
      :vendor_id,
      :bill_id,
      :payment_number,
      :amount,
      :currency,
      :payment_date,
      :payment_method,
      :payment_account_id,
      :payment_method_type,
      :payment_method_details,
      :memo,
      :status,
      :approval_status,
      :is_1099_eligible,
      :form_1099_type,
      :allocations,
      :metadata
    ],
    required: [:payment_id, :vendor_id, :amount, :currency],
    default_source_from: :payment_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:payment_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:subsidiary_id, :string)
    field(:vendor_id, :string)
    field(:bill_id, :string)
    field(:payment_number, :string)
    # Decimal as string
    field(:amount, :string)
    field(:currency, :string)
    field(:payment_date, :date)
    field(:payment_method, :string)
    field(:payment_account_id, :string)
    field(:payment_method_type, :string)
    field(:payment_method_details, :map, default: %{})
    field(:memo, :string)
    field(:status, :string)
    field(:approval_status, :string)
    field(:is_1099_eligible, :boolean, default: false)
    field(:form_1099_type, :string)
    field(:allocations, {:array, :map}, default: [])
    field(:metadata, :map)
  end
end
