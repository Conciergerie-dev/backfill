# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.VendorBillListConfig do
  @moduledoc """
  List view configuration for Vendor Bills.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.VendorBillProjectionMetadata

  @impl true
  def columns do
    VendorBillProjectionMetadata.list_columns() ++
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
  def default_visible_columns, do: VendorBillProjectionMetadata.default_visible_columns()

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Vendor", "vendor_id"},
      {"Status", "approval_status"},
      {"Month", "month"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Date", "document_date"},
      {"Number", "document_number"},
      {"Amount", "total_amount"},
      {"Amount Remaining", "amount_remaining"},
      {"Due Date", "due_date"},
      {"Created", "inserted_at"}
    ]
  end

  @impl true
  def default_sort do
    {"document_date", :desc}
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
        options: [{"All Status", ""} | VendorBillProjectionMetadata.status_filter_options()]
      },
      %{
        type: :select,
        key: :source,
        label: "Source",
        options: [
          {"All Sources", ""},
          {"QuickBooks", "qbo"},
          {"CSV", "csv"},
          {"API", "api"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    [
      %{
        id: "post",
        label: "Post",
        icon: "hero-check-circle",
        dangerous?: false,
        requires_input?: true
      }
    ]
  end
end
