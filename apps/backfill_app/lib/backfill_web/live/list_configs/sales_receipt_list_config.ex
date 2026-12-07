# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.SalesReceiptListConfig do
  @moduledoc """
  List view configuration for Sales Receipt records.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.SalesReceiptProjectionMetadata, as: M

  @impl true
  def columns do
    M.list_columns()
  end

  @impl true
  def default_visible_columns do
    M.default_visible_columns()
  end

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Category", "category"},
      {"Status", "approval_status"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Date", "receipt_date"},
      {"Number", "document_number"},
      {"Customer", "customer_name"},
      {"Amount", "amount"},
      {"Category", "category"},
      {"Source", "source_system"}
    ]
  end

  @impl true
  def default_sort do
    {"receipt_date", :desc}
  end

  @impl true
  def filter_config do
    [
      %{
        type: :date_range_picker,
        from_key: :date_from,
        to_key: :date_to,
        label: "Date"
      },
      %{
        type: :select,
        key: :status,
        label: "Status",
        options: [{"All Status", ""} | M.status_filter_options()]
      },
      %{
        type: :select,
        key: :category,
        label: "Category",
        options: [
          {"All Categories", ""},
          {"Services", "services"},
          {"Product Sales", "product_sales"},
          {"Consulting", "consulting"},
          {"Interest", "interest"},
          {"Rental", "rental"},
          {"Royalties", "royalties"},
          {"Other", "other"}
        ]
      },
      %{
        type: :select,
        key: :source,
        label: "Source",
        options: [
          {"All Sources", ""},
          {"Manual", "manual"},
          {"Bank Import", "bank_import"},
          {"QuickBooks", "quickbooks"},
          {"API", "api"},
          {"MCP", "mcp"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    []
  end
end
