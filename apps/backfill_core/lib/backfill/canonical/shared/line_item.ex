# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.Shared.LineItem do
  @moduledoc """
  Base line item structure - for reference only.

  This module defines the standard fields shared across all transaction document
  line items (Invoice, CreditMemo, SalesOrder, PurchaseOrder, etc.).

  ## IMPORTANT

  This is NOT used via macro - each document MUST copy these fields explicitly
  into their own LineItem modules. This ensures full transparency and allows
  each document type to extend with document-specific fields.

  ## Base Fields

  - `line_number` - Sequential line number (1, 2, 3, ...)
  - `line_ref` - External reference/ID for this line
  - `line_type` - Type of line: `:product`, `:service`, `:discount`, `:tax`, `:shipping`
  - `detail` - Typed discriminator payload for item/discount/subtotal/description-only rows
  - `description` - Line item description
  - `amount` - Total amount for this line (quantity × unit_amount - discount_amount + tax_amount)
  - `currency` - ISO 4217 currency code (e.g., "USD")
  - `quantity` - Quantity
  - `unit_amount` - Price per unit
  - `sku` - Stock keeping unit / product code
  - `product_id` - Reference to Product canonical ID
  - `class_id` - Typed reference to Finance.Class for standard segment reporting
  - `location_id` - Typed reference to Finance.Location for standard segment reporting
  - `tax_code` - Tax code identifier
  - `tax_amount` - Tax amount for this line
  - `tax_details` - Jurisdiction/provider tax detail rows for this line
  - `discount_amount` - Discount amount for this line
  - `amount_includes_tax` - Whether amount includes tax (default: false)
  - `product` - Embedded product snapshot
  - `metadata` - Additional connector-specific data

  ## Line Type Enum

  - `:product` - Physical or digital product
  - `:service` - Service item
  - `:discount` - Discount line (negative amount)
  - `:tax` - Tax line
  - `:shipping` - Shipping/freight charge

  ## Usage

  Do NOT use this struct directly. Instead, copy all fields explicitly:

      defmodule Backfill.Canonical.Invoice.LineItem do
        defstruct [
          # Base fields (copied explicitly, NO macro)
          :line_number,
          :line_ref,
          :line_type,
          :detail,
          :description,
          :amount,
          :currency,
          :quantity,
          :unit_amount,
          :sku,
          :product_id,
          :class_id,
          :location_id,
          :tax_code,
          :tax_amount,
          tax_details: [],
          :discount_amount,
          amount_includes_tax: false,
          product: %{},

          # Invoice-specific extensions
          :order_line_ref,
          :fulfillment_line_ref,

          metadata: %{}
        ]
      end
  """

  defstruct [
    :line_number,
    :line_ref,
    :line_type,
    :detail,
    :description,
    :amount,
    :currency,
    :quantity,
    :unit_amount,
    :sku,
    :product_id,
    :class_id,
    :location_id,
    :tax_code,
    :tax_amount,
    :taxable_amount,
    :tax_rate,
    :tax_status,
    :tax_exempt_reason,
    :discount_amount,
    amount_includes_tax: false,
    tax_details: [],
    product: %{},
    metadata: %{}
  ]

  @type line_type ::
          :product | :service | :discount | :tax | :shipping | :subtotal | :description_only
  @type detail :: Backfill.Canonical.Shared.LineItemDetail.detail()
  @type tax_status :: :taxable | :exempt | :zero_rated | :reverse_charge | :not_applicable

  @type t :: %__MODULE__{
          line_number: integer() | nil,
          line_ref: String.t() | nil,
          line_type: line_type() | nil,
          detail: detail() | nil,
          description: String.t() | nil,
          amount: Decimal.t() | nil,
          currency: String.t() | nil,
          quantity: Decimal.t() | nil,
          unit_amount: Decimal.t() | nil,
          sku: String.t() | nil,
          product_id: String.t() | nil,
          class_id: String.t() | nil,
          location_id: String.t() | nil,
          tax_code: String.t() | nil,
          tax_amount: Decimal.t() | nil,
          taxable_amount: Decimal.t() | nil,
          tax_rate: Decimal.t() | nil,
          tax_status: tax_status() | String.t() | nil,
          tax_exempt_reason: String.t() | nil,
          discount_amount: Decimal.t() | nil,
          amount_includes_tax: boolean(),
          tax_details: [map()],
          product: map(),
          metadata: map()
        }
end
