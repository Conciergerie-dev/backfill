# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DashboardConfig do
  @moduledoc """
  Defines which dashboard widgets can be hidden by admins, plus scalar
  dashboard settings, stored in the `dashboard_config` map on the Tenant.

  Follows the `Backfill.NavVisibility` pattern: the map stores `key => false`
  for hidden widgets; keys absent from the map (or set to `true`) are visible
  by default. Scalar settings live under their own string keys and fall back
  to defaults when absent or invalid.

  The KPI strip and the "To approve" queue are intentionally not hideable —
  they are the point of the page.
  """

  @hideable_widgets %{
    "cash_flow" => "Cash Flow chart",
    "spend_breakdown" => "Spend by Account",
    "top_vendors" => "Top Vendors",
    "recent_activity" => "Recent Activity",
    "bank_accounts" => "Bank Accounts",
    "inbox" => "Inbox",
    "ar_card" => "Invoices (AR)",
    "ap_card" => "Bills (AP)",
    "audit_log" => "Audit Log (admins only)"
  }

  @activity_tabs ~w(invoices payments bills)
  @vendor_windows ~w(30 90 ytd)

  @doc "Returns the map of hideable widget keys to display labels."
  def hideable_widgets, do: @hideable_widgets

  @doc "Returns the valid Recent Activity tab keys."
  def activity_tabs, do: @activity_tabs

  @doc "Returns the valid Top Vendors window keys."
  def vendor_windows, do: @vendor_windows

  @doc """
  Returns `true` if the given widget is visible.

  Widgets not present in the map default to visible. Only an explicit
  `false` value hides a widget.
  """
  def visible?(config, key) when is_map(config) do
    Map.get(config, key, true) != false
  end

  def visible?(_, _), do: true

  @doc "Returns the configured default Recent Activity tab (default: invoices)."
  def default_activity_tab(config) when is_map(config) do
    case Map.get(config, "recent_activity_default_tab") do
      tab when tab in @activity_tabs -> tab
      _ -> "invoices"
    end
  end

  def default_activity_tab(_), do: "invoices"

  @doc "Returns the configured default Top Vendors window (default: 90 days)."
  def default_vendor_window(config) when is_map(config) do
    case Map.get(config, "top_vendors_window") do
      window when window in @vendor_windows -> window
      _ -> "90"
    end
  end

  def default_vendor_window(_), do: "90"
end
