# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.BillPayment do
  @moduledoc """
  Data contract for the Bill Payment canonical object.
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

    field(:vendor_id, :string, label: "Vendor ID")
    field(:bill_id, :string, label: "Bill ID")
    field(:payment_number, :string, label: "Payment Number", sortable: true)
    field(:amount, :decimal, required: true, label: "Amount", sortable: true)
    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:payment_date, :date, required: true, label: "Date", sortable: true)
    field(:payment_method, :string, label: "Payment Method")

    field(:payment_method_type, :string,
      label: "Payment Method Type",
      enum: @payment_method_types
    )

    field(:payment_method_details, :map, default: %{}, label: "Payment Method Details")
    field(:status, :string, label: "Status", sortable: true, enum: ~w(pending completed void))

    field(:approval_status, :string,
      label: "Approval Status",
      sortable: true,
      enum: ~w(draft pending_approval approved rejected void)
    )

    field(:is_1099_eligible, :boolean, default: false, label: "1099 Eligible")
    field(:form_1099_type, :string, label: "1099 Form Type")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
  end
end
