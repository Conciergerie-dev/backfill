# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.VendorCreditListConfig do
  @moduledoc """
  List view configuration for Vendor Credit records.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.VendorCreditProjectionMetadata, as: M

  @impl true
  def columns do
    M.list_columns() ++
      [
        %{
          id: "inserted_at",
          label: "Created",
          sortable: true,
          default_visible: false,
          width: "w-32"
        }
      ]
  end

  @impl true
  def default_visible_columns do
    M.default_visible_columns()
  end

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Vendor", "vendor_id"},
      {"Status", "status"},
      {"Month", "month"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Date", "credit_date"},
      {"Number", "document_number"},
      {"Amount", "total_amount"},
      {"Created", "inserted_at"}
    ]
  end

  @impl true
  def default_sort do
    {"credit_date", :desc}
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
        key: :source,
        label: "Source",
        options: [
          {"All Sources", ""},
          {"QuickBooks", "qbo"},
          {"CSV", "csv"},
          {"API", "api"},
          {"Manual", "manual"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    [
      %{
        id: "void",
        label: "Void",
        icon: "hero-x-circle",
        dangerous?: true
      }
    ]
  end
end
