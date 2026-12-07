# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.PayoutListConfig do
  @moduledoc """
  List view configuration for Payouts.
  """
  @behaviour BackfillWeb.ListViewConfig

  @impl true
  def columns do
    [
      %{
        id: "arrival_date",
        label: "Arrival Date",
        sortable: true,
        default_visible: true,
        width: "w-28"
      },
      %{
        id: "source_id",
        label: "Reference",
        sortable: false,
        default_visible: true,
        width: "w-36"
      },
      %{
        id: "amount",
        label: "Amount",
        sortable: true,
        default_visible: true,
        width: "w-28",
        align: :right
      },
      %{
        id: "currency",
        label: "Currency",
        sortable: false,
        default_visible: false,
        width: "w-20"
      },
      %{
        id: "status",
        label: "Status",
        sortable: true,
        default_visible: true,
        width: "w-24"
      },
      %{
        id: "reconciled",
        label: "Reconciled",
        sortable: false,
        default_visible: true,
        width: "w-28"
      },
      %{
        id: "method",
        label: "Method",
        sortable: false,
        default_visible: false,
        width: "w-24"
      },
      %{
        id: "direction",
        label: "Direction",
        sortable: false,
        default_visible: false,
        width: "w-24"
      },
      %{
        id: "destination",
        label: "Destination",
        sortable: false,
        default_visible: false,
        width: "w-32"
      },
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
    ["arrival_date", "source_id", "amount", "status", "reconciled"]
  end

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Status", "status"},
      {"Reconciled", "reconciled"},
      {"Month", "month"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Arrival Date", "arrival_date"},
      {"Amount", "amount"},
      {"Created", "inserted_at"}
    ]
  end

  @impl true
  def default_sort do
    {"arrival_date", :desc}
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
        options: [
          {"All Status", ""},
          {"Paid", "paid"},
          {"Pending", "pending"},
          {"In Transit", "in_transit"},
          {"Canceled", "canceled"},
          {"Failed", "failed"}
        ]
      },
      %{
        type: :select,
        key: :reconciled,
        label: "Reconciled",
        options: [
          {"All", ""},
          {"Yes", "yes"},
          {"No", "no"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    []
  end
end
