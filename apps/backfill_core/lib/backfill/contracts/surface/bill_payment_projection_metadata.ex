# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.BillPaymentProjectionMetadata do
  @moduledoc """
  Shared bill payment list and dataset metadata derived from bill payment projections.
  """

  alias Backfill.Contracts.Surface.BillPaymentProjections
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @statuses ~w(pending completed void)
  @approval_statuses ~w(draft pending_approval approved rejected void)

  @list_fields [
    %{path: :payment_date, label: "Date", sortable: true, default_visible: true, width: "w-28"},
    %{path: :payment_id, source_path: :source_id, label: "Payment", default_visible: true},
    %{path: :payment_number, label: "Payment Number", default_visible: false},
    %{
      path: :vendor,
      source_path: :vendor_id,
      label: "Vendor",
      sortable: true,
      default_visible: true
    },
    %{path: :bill_id, label: "Bill", default_visible: false},
    %{
      path: :amount,
      label: "Amount",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right
    },
    %{path: :currency, default_visible: false, width: "w-20"},
    %{path: :payment_method, label: "Method", default_visible: true, width: "w-28"},
    %{path: :payment_method_type, label: "Method Type", default_visible: false, width: "w-28"},
    %{
      path: :status,
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-24",
      enum: @statuses
    },
    %{
      path: :approval_status,
      label: "Approval",
      sortable: true,
      default_visible: false,
      width: "w-32",
      enum: @approval_statuses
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
    projection_module: BillPaymentProjections,
    list_fields: @list_fields,
    status_filter_values: @statuses
  )

  _ = @list_fields
end
