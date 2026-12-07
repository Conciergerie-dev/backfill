# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.InvoiceListConfig do
  @moduledoc """
  List view configuration for Invoices.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.InvoiceProjectionMetadata

  @impl true
  def columns do
    InvoiceProjectionMetadata.list_columns() ++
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
    InvoiceProjectionMetadata.default_visible_columns()
  end

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Customer", "customer_id"},
      {"Status", "approval_status"},
      {"Month", "month"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Date", "document_date"},
      {"Number", "document_number"},
      {"Customer", "customer"},
      {"Amount", "total_amount"},
      {"Balance Due", "balance_due"},
      {"Due Date", "due_date"},
      {"Effective Date", "effective_date"},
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
        options: [{"All Status", ""} | InvoiceProjectionMetadata.status_filter_options()]
      },
      %{
        type: :select,
        key: :source,
        label: "Source",
        options: [
          {"All Sources", ""},
          {"Stripe", "stripe"},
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
        id: "mark_paid",
        label: "Mark Paid",
        icon: "hero-check-circle",
        dangerous?: false
      },
      %{
        id: "void",
        label: "Void",
        icon: "hero-x-circle",
        dangerous?: true
      }
    ]
  end
end
