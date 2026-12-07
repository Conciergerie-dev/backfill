# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.VendorCreditProjectionMetadata do
  @moduledoc """
  Shared vendor credit list and dataset metadata derived from vendor credit projections.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.VendorCreditProjections
  alias Backfill.Contracts.Surface.VendorCreditStatus
  require ProjectionSupport

  @display_status_values VendorCreditStatus.display_values()

  @list_fields [
    %{path: :credit_date, label: "Date", sortable: true, default_visible: true, width: "w-28"},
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
      path: :amount_remaining,
      label: "Remaining",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right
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
      id: "status",
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-24",
      schema: %{"type" => "string"},
      enum: @display_status_values
    },
    %{
      path: :application_status,
      label: "Application",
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
    }
  ]

  ProjectionSupport.define_metadata(
    projection_module: VendorCreditProjections,
    list_fields: @list_fields,
    status_filter_values: @display_status_values
  )

  _ = @list_fields
end
