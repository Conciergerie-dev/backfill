# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.SalesOrderProjectionMetadata do
  @moduledoc """
  Shared sales order list and dataset metadata derived from sales order projections.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.SalesOrderProjections
  require ProjectionSupport

  @statuses ~w(draft open partially_fulfilled fulfilled partially_invoiced invoiced closed canceled void)
  @id_column %{id: "id", label: "ID", sortable: false, default_visible: false}
  @id_property %{"id" => %{"type" => "string", "format" => "uuid"}}

  @list_fields [
    %{path: :issued_at, label: "Date", sortable: true, default_visible: true, width: "w-28"},
    %{
      path: :document_number,
      label: "Number",
      sortable: true,
      default_visible: true,
      width: "w-32"
    },
    %{
      id: "customer",
      source_path: :customer_name,
      label: "Customer",
      sortable: false,
      default_visible: true
    },
    %{
      path: :total_amount,
      label: "Amount",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right
    },
    %{path: :status, label: "Status", sortable: true, default_visible: true, width: "w-24"},
    %{
      path: :approval_status,
      label: "Approval",
      sortable: true,
      default_visible: false,
      width: "w-28"
    },
    %{path: :currency, default_visible: false, width: "w-20"},
    %{
      path: :source_system,
      label: "Source",
      sortable: true,
      default_visible: false,
      width: "w-24"
    },
    %{
      path: :sales_order_id,
      label: "Sales Order ID",
      sortable: false,
      default_visible: false,
      width: "w-36"
    }
  ]

  ProjectionSupport.define_metadata(
    projection_module: SalesOrderProjections,
    list_fields: @list_fields,
    base_columns: [@id_column],
    base_properties: @id_property,
    include_id_base_row: true,
    status_filter_values: @statuses
  )

  _ = @list_fields
  _ = @id_column
  _ = @id_property
end
