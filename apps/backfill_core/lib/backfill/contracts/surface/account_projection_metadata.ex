# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.AccountProjectionMetadata do
  @moduledoc """
  Shared account list and dataset metadata derived from account projections.
  """

  alias Backfill.Contracts.Surface.AccountProjections
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @account_types ~w(asset liability equity revenue expense)
  @id_column %{id: "id", label: "ID", sortable: false, default_visible: false}
  @id_property %{"id" => %{"type" => "string", "format" => "uuid"}}

  @list_fields [
    %{path: :name, label: "Name", sortable: true, default_visible: true},
    %{path: :code, label: "Code", sortable: true, default_visible: true, width: "w-24"},
    %{path: :type, label: "Type", sortable: true, default_visible: true, width: "w-24"},
    %{path: :sub_type, label: "Sub Type", sortable: true, default_visible: false},
    %{path: :slot, label: "Slot", sortable: true, default_visible: false, width: "w-28"},
    %{path: :subsidiary_id, label: "Subsidiary", sortable: true, default_visible: false},
    %{path: :active, label: "Active", sortable: true, default_visible: true, width: "w-20"},
    %{path: :parent_name, label: "Parent", sortable: true, default_visible: false},
    %{path: :description, label: "Description", sortable: false, default_visible: false},
    %{
      path: :source_system,
      label: "Source",
      sortable: true,
      default_visible: false,
      width: "w-24"
    },
    %{
      path: :account_id,
      label: "Account ID",
      sortable: false,
      default_visible: false,
      width: "w-36"
    }
  ]

  ProjectionSupport.define_metadata(
    projection_module: AccountProjections,
    list_fields: @list_fields,
    base_columns: [@id_column],
    base_properties: @id_property,
    include_id_base_row: true,
    status_filter_values: @account_types
  )

  _ = @list_fields
  _ = @id_column
  _ = @id_property
end
