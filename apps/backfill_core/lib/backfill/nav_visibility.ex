# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.NavVisibility do
  @moduledoc """
  Defines which navigation items can be hidden by admins and provides
  a helper to check visibility.

  The `nav_visibility` map on the Tenant stores `key => false` for hidden items.
  Keys absent from the map (or set to `true`) are visible by default.
  """

  @hideable_items %{
    # Money In (optional items)
    "quotes" => "Quotes",
    "sales_orders" => "Sales Orders",
    "sales_receipts" => "Sales Receipts",
    "credit_memos" => "Credit Memos",
    "refund_receipts" => "Refund Receipts",
    # Money Out (optional items)
    "purchase_orders" => "Purchase Orders",
    "vendor_credits" => "Vendor Credits",
    # Banking (optional items)
    "transfers" => "Transfers",
    "deposits" => "Deposits",
    "payouts" => "Payouts",
    # Accounting (optional items)
    "dimensions" => "Dimensions"
  }

  @doc "Returns the map of hideable item keys to display labels."
  def hideable_items, do: @hideable_items

  @doc """
  Returns `true` if the given nav key is visible.

  Items not present in the map default to visible.
  Only an explicit `false` value hides an item.
  """
  def visible?(nav_visibility, key) when is_map(nav_visibility) do
    Map.get(nav_visibility, key, true) != false
  end

  def visible?(_, _), do: true
end
