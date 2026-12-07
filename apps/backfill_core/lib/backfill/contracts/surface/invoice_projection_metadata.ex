# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.InvoiceProjectionMetadata do
  @moduledoc """
  Shared invoice list and dataset metadata derived from invoice projections.

  `due_date` remains the compatibility column name for list and dataset
  consumers, but it is sourced from canonical `due_at`, not from the accounting
  effective date.
  """

  alias Backfill.Contracts.Canonical.InvoiceStatus
  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.InvoiceProjections
  require ProjectionSupport

  @list_fields [
    %{path: :id, label: "ID", default_visible: false, width: "w-40"},
    %{path: :document_date, label: "Date", sortable: true, default_visible: true, width: "w-28"},
    %{
      path: :document_number,
      label: "Number",
      sortable: true,
      default_visible: true,
      width: "w-32"
    },
    %{path: :subsidiary_id, label: "Subsidiary", default_visible: false, width: "w-32"},
    %{path: :customer_name, label: "Customer", sortable: true, default_visible: true},
    %{
      id: "due_date",
      path: :due_at,
      label: "Due Date",
      sortable: true,
      default_visible: true,
      width: "w-28"
    },
    %{
      path: :effective_date,
      label: "Effective Date",
      sortable: true,
      default_visible: false,
      width: "w-28"
    },
    %{
      path: :total_amount,
      label: "Amount",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right
    },
    %{
      id: "balance_due",
      label: "Balance Due",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right,
      schema: %{"type" => "number"}
    },
    %{path: :tax_amount, label: "Tax", default_visible: false, width: "w-24", align: :right},
    %{path: :currency, default_visible: false, width: "w-20"},
    %{
      path: :status,
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-24",
      enum: InvoiceStatus.approval_values()
    },
    %{
      path: :source_system,
      label: "Source",
      sortable: true,
      default_visible: false,
      width: "w-24"
    }
  ]

  ProjectionSupport.define_metadata(
    projection_module: InvoiceProjections,
    list_fields: @list_fields,
    status_filter_values: InvoiceStatus.approval_values()
  )

  _ = @list_fields
end
