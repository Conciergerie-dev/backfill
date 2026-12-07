# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.ItemListConfig do
  @moduledoc """
  List view configuration for Items/Products.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.ItemProjectionMetadata, as: M

  @impl true
  def columns,
    do:
      M.list_columns() ++
        [
          %{
            id: "updated_at",
            label: "Updated",
            sortable: true,
            default_visible: true,
            width: "w-32"
          }
        ]

  @impl true
  def default_visible_columns, do: M.default_visible_columns() ++ ["updated_at"]

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Type", "item_type"},
      {"Source", "source_system"},
      {"Status", "active"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Name", "name"},
      {"SKU", "sku"},
      {"Type", "item_type"},
      {"Updated", "updated_at"}
    ]
  end

  @impl true
  def default_sort do
    {"name", :asc}
  end

  @impl true
  def filter_config do
    [
      %{
        type: :select,
        key: :type,
        label: "Type",
        options: [
          {"All Types", ""},
          {"Service", "service"},
          {"Product", "good"}
        ]
      },
      %{
        type: :select,
        key: :active,
        label: "Status",
        options: [
          {"All Status", ""},
          {"Active", "true"},
          {"Inactive", "false"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    [
      %{
        id: "activate",
        label: "Activate",
        icon: "hero-check-circle",
        dangerous?: false
      },
      %{
        id: "deactivate",
        label: "Deactivate",
        icon: "hero-x-circle",
        dangerous?: true
      }
    ]
  end
end
