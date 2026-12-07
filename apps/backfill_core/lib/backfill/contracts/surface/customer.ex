# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.Customer do
  @moduledoc """
  Data contract for the Customer canonical object.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:customer_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Customer ID"
    )

    field(:name, :string, required: true, label: "Name", sortable: true)
    field(:email, :string, label: "Email", sortable: true)
    field(:phone, :string, label: "Phone")
    field(:currency, :string, default: "USD", label: "Currency")
    field(:company_name, :string, label: "Company", sortable: true)
    field(:description, :string, label: "Description")
    field(:credit_limit, :decimal, label: "Credit Limit")
    field(:sales_rep_id, :string, label: "Sales Rep ID")
    field(:price_level_id, :string, label: "Price Level ID")
    field(:category_ids, {:array, :string}, label: "Category IDs")
    field(:tax_exempt, :boolean, label: "Tax Exempt")

    field(:tax_exempt_status, :string,
      label: "Tax Exempt Status",
      enum: ~w(none exempt pending reverse_charge)
    )

    field(:tax_exempt_reason, :string, label: "Tax Exempt Reason")
    field(:tax_exemption_certificate, :map, composite: true, label: "Tax Exemption Certificate")
    field(:balance, :decimal, label: "Balance", sortable: true, computed: true)
    field(:address, :map, composite: true, label: "Address")
    field(:billing_address, :map, composite: true, label: "Billing Address")
    field(:shipping_address, :map, composite: true, label: "Shipping Address")

    field(:tax_ids, {:array, :map},
      label: "Tax IDs",
      doc:
        "Government-issued tax identifiers for the customer, such as US EIN, SSN, or ITIN, or country-specific VAT, GST, or ABN registrations."
    )

    field(:source_system, :string,
      system: true,
      label: "Source",
      sortable: true,
      enum: ~w(stripe qbo api csv_upload manual)
    )

    field(:metadata, :map, default: %{})
  end
end
