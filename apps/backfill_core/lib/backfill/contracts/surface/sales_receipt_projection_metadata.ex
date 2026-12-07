# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.SalesReceiptProjectionMetadata do
  @moduledoc """
  Shared sales receipt list and dataset metadata derived from sales receipt projections.

  `customer_name`, `description`, `category`, and `approval_status` remain
  compatibility fields for current list and dataset consumers while the
  canonical contract settles on the richer nested sales receipt authority.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.SalesReceiptProjections
  require ProjectionSupport

  @approval_statuses ~w(draft pending_approval approved rejected void)

  @list_fields [
    %{
      id: "receipt_date",
      projection_path: :receipt_date,
      label: "Date",
      sortable: true,
      default_visible: true,
      width: "w-28"
    },
    %{
      id: "document_number",
      projection_path: :document_number,
      label: "Number",
      sortable: true,
      default_visible: true,
      width: "w-32"
    },
    %{
      id: "customer_name",
      label: "Customer",
      sortable: true,
      default_visible: true,
      schema: %{"type" => "string"}
    },
    %{
      id: "description",
      label: "Description",
      default_visible: true,
      schema: %{"type" => "string"}
    },
    %{
      id: "amount",
      projection_path: :total_amount,
      label: "Amount",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right
    },
    %{
      id: "currency",
      projection_path: :currency,
      default_visible: false,
      width: "w-20"
    },
    %{
      id: "payment_method",
      projection_path: :payment_method,
      label: "Payment Method",
      default_visible: false,
      width: "w-32"
    },
    %{
      id: "category",
      label: "Category",
      sortable: true,
      default_visible: false,
      width: "w-28",
      schema: %{"type" => "string"}
    },
    %{
      id: "approval_status",
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-24",
      schema: %{"type" => "string", "enum" => @approval_statuses}
    },
    %{
      id: "source_system",
      projection_path: :source_system,
      label: "Source",
      sortable: true,
      default_visible: false,
      width: "w-24"
    }
  ]

  ProjectionSupport.define_metadata(
    projection_module: SalesReceiptProjections,
    list_fields: @list_fields,
    status_filter_values: @approval_statuses
  )

  _ = @list_fields
end
