# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.ItemProjectionMetadata do
  @moduledoc """
  Shared item/product list and dataset metadata derived from item projections.
  """

  alias Backfill.Contracts.Surface.ItemProjections
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @list_fields [
    %{
      path: :product_id,
      label: "Product ID",
      sortable: true,
      default_visible: false,
      width: "w-36"
    },
    %{path: :name, label: "Name", sortable: true, default_visible: true},
    %{path: :sku, label: "SKU", sortable: true, default_visible: true, width: "w-28"},
    %{path: :type, label: "Type", sortable: true, default_visible: true, width: "w-24"},
    %{
      path: :unit_price,
      label: "Price",
      sortable: true,
      default_visible: false,
      width: "w-24",
      align: :right
    },
    %{
      path: :preferred_vendor_id,
      label: "Preferred Vendor",
      sortable: false,
      default_visible: false,
      width: "w-40"
    },
    %{path: :class_id, label: "Class", sortable: false, default_visible: false, width: "w-32"},
    %{path: :subsidiary_id, label: "Subsidiary", sortable: false, default_visible: false},
    %{
      path: :locations,
      label: "Locations",
      sortable: false,
      default_visible: false,
      width: "w-40"
    },
    %{
      path: :source_system,
      label: "Source",
      sortable: true,
      default_visible: true,
      width: "w-24"
    },
    %{path: :active, label: "Status", sortable: true, default_visible: true, width: "w-24"}
  ]

  ProjectionSupport.define_metadata(
    projection_module: ItemProjections,
    list_fields: @list_fields
  )

  _ = @list_fields
end
