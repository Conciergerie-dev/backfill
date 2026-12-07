# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.Payment do
  @moduledoc """
  Data contract for the Payment canonical object.
  """
  use Backfill.Contracts.Schema

  @payment_method_types Backfill.Canonical.PaymentMethodType.types()

  contract do
    field(:payment_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Payment ID"
    )

    field(:amount, :decimal, required: true, label: "Amount", sortable: true)
    field(:currency, :string, required: true, default: "USD", label: "Currency")

    field(:status, :string,
      required: true,
      label: "Status",
      sortable: true,
      enum: ~w(pending completed failed refunded void)
    )

    field(:customer_id, :string, label: "Customer ID")
    field(:invoice_id, :string, label: "Invoice ID")
    field(:payment_method, :string, label: "Payment Method")

    field(:payment_method_type, :string,
      label: "Payment Method Type",
      enum: @payment_method_types
    )

    field(:payment_method_details, :map, default: %{}, label: "Payment Method Details")
    field(:occurred_at, :datetime, required: true, label: "Date", sortable: true)
    field(:deposit_account_id, :string, label: "Deposit Account")
    field(:fee_amount, :decimal, label: "Fee")
    field(:net_amount, :decimal, label: "Net Amount")
    field(:tax_amount, :decimal, label: "Tax")
    field(:exchange_rate, :decimal, label: "Exchange Rate")
    field(:reference_number, :string, label: "Reference")
    field(:dimensions, :map, default: %{}, label: "Dimensions")
    field(:source_system, :string, system: true, label: "Source", sortable: true)
    field(:metadata, :map, default: %{})
  end
end
