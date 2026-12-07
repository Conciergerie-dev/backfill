# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.CustomerProjectionMetadata do
  @moduledoc """
  Shared customer list and dataset metadata derived from customer projections.
  """

  alias Backfill.Contracts.Surface.CustomerProjections
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @list_fields [
    %{path: :name, label: "Name", sortable: true, default_visible: true},
    %{path: :email, label: "Email", sortable: true, default_visible: true},
    %{path: :company_name, label: "Company", sortable: true, default_visible: true},
    %{path: :phone, label: "Phone", sortable: false, default_visible: false, width: "w-32"},
    %{path: :currency, label: "Currency", sortable: false, default_visible: false, width: "w-20"},
    %{
      path: :credit_limit,
      label: "Credit Limit",
      sortable: true,
      default_visible: false,
      width: "w-28"
    },
    %{path: :sales_rep_id, label: "Sales Rep", sortable: true, default_visible: false},
    %{path: :price_level_id, label: "Price Level", sortable: true, default_visible: false},
    %{path: :category_ids, label: "Categories", sortable: false, default_visible: false},
    %{
      path: :source_system,
      label: "Source",
      sortable: true,
      default_visible: true,
      width: "w-24"
    },
    %{
      path: :customer_id,
      label: "Customer ID",
      sortable: false,
      default_visible: false,
      width: "w-36"
    }
  ]
  @id_column %{id: "id", label: "ID", sortable: false, default_visible: false}
  @id_property %{"id" => %{"type" => "string", "format" => "uuid"}}

  ProjectionSupport.define_metadata(
    projection_module: CustomerProjections,
    list_fields: @list_fields,
    base_columns: [@id_column],
    base_properties: @id_property,
    include_id_base_row: true
  )

  _ = @list_fields
  _ = @id_column
  _ = @id_property
end
