# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.LineItemDetail do
  @moduledoc """
  Contract type for canonical line item detail discriminator payloads.
  """

  alias Backfill.Contracts.Field

  @detail_types ~w(item discount subtotal description_only)

  @doc """
  Returns the reusable object type used by canonical line-item contracts.
  """
  def type do
    {:object,
     [
       %Field{
         name: :type,
         type: :string,
         required: true,
         enum_values: @detail_types,
         label: "Detail Type",
         doc:
           "Line-detail variant. item covers product or service rows; discount, subtotal, and description_only represent non-item rows."
       },
       %Field{name: :item_id, type: :string, label: "Item ID"},
       %Field{name: :sku, type: :string, label: "SKU"},
       %Field{name: :quantity, type: :decimal, label: "Quantity"},
       %Field{name: :unit_amount, type: :decimal, label: "Unit Amount"},
       %Field{name: :account_id, type: :string, label: "Account ID"},
       %Field{name: :class_id, type: :string, label: "Class ID"},
       %Field{name: :location_id, type: :string, label: "Location ID"},
       %Field{name: :product, type: :map, label: "Product"},
       %Field{name: :discount_amount, type: :decimal, label: "Discount Amount"},
       %Field{name: :discount_percent, type: :decimal, label: "Discount Percent"},
       %Field{name: :basis_amount, type: :decimal, label: "Basis Amount"},
       %Field{name: :subtotal_amount, type: :decimal, label: "Subtotal Amount"},
       %Field{name: :metadata, type: :map, label: "Metadata"}
     ]}
  end
end
