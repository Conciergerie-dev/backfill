# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.PurchaseOrderProjectionMetadata do
  @moduledoc """
  Shared purchase order list and dataset metadata derived from purchase order projections.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.PurchaseOrderProjections
  require ProjectionSupport

  @approval_statuses ~w(draft pending_approval approved rejected void)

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
      id: "vendor",
      source_path: :vendor_name,
      label: "Vendor",
      sortable: true,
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
    %{
      path: :approval_status,
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-28"
    },
    %{
      path: :expected_date,
      label: "Expected",
      sortable: true,
      default_visible: true,
      width: "w-28"
    },
    %{path: :currency, default_visible: false, width: "w-20"},
    %{
      path: :source_system,
      label: "Source",
      sortable: true,
      default_visible: false,
      width: "w-24"
    }
  ]

  ProjectionSupport.define_metadata(
    projection_module: PurchaseOrderProjections,
    list_fields: @list_fields,
    status_filter_values: @approval_statuses
  )

  _ = @list_fields
end
