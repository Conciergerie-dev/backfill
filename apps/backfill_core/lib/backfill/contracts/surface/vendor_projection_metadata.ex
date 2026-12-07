# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.VendorProjectionMetadata do
  @moduledoc """
  Shared vendor list and dataset metadata derived from vendor projections.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.VendorProjections
  require ProjectionSupport

  @list_fields [
    %{path: :name, label: "Name", sortable: true, default_visible: true},
    %{path: :email, label: "Email", sortable: true, default_visible: true},
    %{path: :company_name, label: "Company", sortable: true, default_visible: true},
    %{path: :phone, label: "Phone", sortable: false, default_visible: false, width: "w-32"},
    %{path: :currency, label: "Currency", sortable: false, default_visible: false, width: "w-20"},
    %{
      path: :default_expense_account_id,
      label: "Default Expense Account",
      sortable: false,
      default_visible: false,
      width: "w-40"
    },
    %{
      path: :accounts_payable_account_id,
      label: "Accounts Payable Account",
      sortable: false,
      default_visible: false,
      width: "w-40"
    },
    %{
      path: :category_ids,
      label: "Categories",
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
    %{
      path: :vendor_id,
      label: "Vendor ID",
      sortable: false,
      default_visible: false,
      width: "w-36"
    }
  ]
  @id_column %{id: "id", label: "ID", sortable: false, default_visible: false}
  @id_property %{"id" => %{"type" => "string", "format" => "uuid"}}

  ProjectionSupport.define_metadata(
    projection_module: VendorProjections,
    list_fields: @list_fields,
    base_columns: [@id_column],
    base_properties: @id_property,
    include_id_base_row: true
  )

  _ = @list_fields
  _ = @id_column
  _ = @id_property
end
