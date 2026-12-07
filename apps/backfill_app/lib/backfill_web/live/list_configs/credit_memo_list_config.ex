# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.CreditMemoListConfig do
  @moduledoc """
  List view configuration for Credit Memo records.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.CreditMemoProjectionMetadata

  @impl true
  def columns do
    CreditMemoProjectionMetadata.list_columns() ++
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
  def default_visible_columns, do: CreditMemoProjectionMetadata.default_visible_columns()

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Customer", "customer_id"},
      {"Status", "status"},
      {"Month", "month"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Date", "issued_at"},
      {"Number", "document_number"},
      {"Amount", "total_amount"},
      {"Created", "inserted_at"}
    ]
  end

  @impl true
  def default_sort do
    {"issued_at", :desc}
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
        options: [{"All Status", ""} | CreditMemoProjectionMetadata.status_filter_options()]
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
        id: "apply",
        label: "Mark Applied",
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
