# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.VendorListConfig do
  @moduledoc """
  List view configuration for Vendors.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.Vendor, as: C
  alias Backfill.Contracts.Surface.VendorProjectionMetadata, as: M

  @impl true
  def columns do
    M.list_columns() ++
      [
        %{
          id: "balance",
          label: "Balance",
          sortable: true,
          default_visible: true,
          width: "w-28",
          align: :right
        },
        C.column(:inserted_at,
          label: "Created",
          sortable: true,
          default_visible: false,
          width: "w-32"
        )
      ]
  end

  @impl true
  def default_visible_columns do
    M.default_visible_columns() ++ ["balance"]
  end

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Source", "source_system"}
    ]
  end

  @impl true
  def sort_options, do: C.sort_options() ++ [{"Created", "inserted_at"}]

  @impl true
  def default_sort do
    {"name", :asc}
  end

  @impl true
  def filter_config do
    [
      %{
        type: :select,
        key: :source,
        label: "Source",
        options: [
          {"All Sources", ""},
          {"QuickBooks", "qbo"},
          {"API", "api"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    []
  end
end
