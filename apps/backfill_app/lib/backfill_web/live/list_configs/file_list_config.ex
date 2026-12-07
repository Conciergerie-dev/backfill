# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.FileListConfig do
  @moduledoc """
  List view configuration for File Cabinet.
  """
  @behaviour BackfillWeb.ListViewConfig

  @impl true
  def columns do
    [
      %{
        id: "filename",
        label: "Filename",
        sortable: true,
        default_visible: true
      },
      %{
        id: "upload_type",
        label: "Type",
        sortable: true,
        default_visible: true,
        width: "w-36"
      },
      %{
        id: "status",
        label: "Status",
        sortable: true,
        default_visible: true,
        width: "w-28"
      },
      %{
        id: "byte_size",
        label: "Size",
        sortable: true,
        default_visible: true,
        width: "w-24",
        align: :right
      },
      %{
        id: "linked_to",
        label: "Linked To",
        sortable: false,
        default_visible: true,
        width: "w-48"
      },
      %{
        id: "inserted_at",
        label: "Uploaded",
        sortable: true,
        default_visible: true,
        width: "w-36"
      }
    ]
  end

  @impl true
  def default_visible_columns do
    ["filename", "upload_type", "status", "byte_size", "linked_to", "inserted_at"]
  end

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Type", "upload_type"},
      {"Status", "status"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Uploaded", "inserted_at"},
      {"Filename", "filename"},
      {"Size", "byte_size"},
      {"Status", "status"}
    ]
  end

  @impl true
  def default_sort do
    {"inserted_at", :desc}
  end

  @impl true
  def filter_config do
    [
      %{
        type: :select,
        key: :upload_type,
        label: "Type",
        options: [
          {"All Types", ""},
          {"CSV Import", "csv_import"},
          {"Document", "document_extraction"},
          {"Invoice Attachment", "invoice_attachment"},
          {"Expense Receipt", "expense_receipt"}
        ]
      },
      %{
        type: :select,
        key: :status,
        label: "Status",
        options: [
          {"All Statuses", ""},
          {"Pending", "pending"},
          {"Uploaded", "uploaded"},
          {"Committed", "committed"},
          {"Failed", "failed"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    [
      %{
        id: "download",
        label: "Download",
        icon: "hero-arrow-down-tray"
      },
      %{
        id: "delete",
        label: "Delete",
        icon: "hero-trash",
        dangerous?: true
      }
    ]
  end
end
