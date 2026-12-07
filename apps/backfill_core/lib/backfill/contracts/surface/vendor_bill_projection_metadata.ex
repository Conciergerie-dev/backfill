# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.VendorBillProjectionMetadata do
  @moduledoc """
  Shared vendor bill list and dataset metadata derived from vendor bill projections.
  """

  alias Backfill.Contracts.Canonical.VendorBillStatus
  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.VendorBillProjections
  require ProjectionSupport

  @list_fields [
    %{
      path: :document_date,
      label: "Date",
      sortable: true,
      default_visible: true,
      width: "w-28"
    },
    %{
      path: :document_number,
      label: "Number",
      sortable: true,
      default_visible: true,
      width: "w-32"
    },
    %{
      path: :vendor,
      source_path: :vendor_id,
      label: "Vendor",
      sortable: true,
      default_visible: true
    },
    %{path: :due_date, label: "Due Date", sortable: true, default_visible: true, width: "w-28"},
    %{
      path: :total_amount,
      label: "Amount",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right
    },
    %{
      id: "amount_remaining",
      label: "Amount Remaining",
      sortable: true,
      default_visible: true,
      width: "w-32",
      align: :right,
      schema: %{"type" => "number"}
    },
    %{path: :currency, default_visible: false, width: "w-20"},
    %{
      path: :approval_status,
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-24",
      enum: VendorBillStatus.approval_values()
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
    projection_module: VendorBillProjections,
    list_fields: @list_fields,
    status_filter_values: VendorBillStatus.approval_values()
  )

  _ = @list_fields
end
