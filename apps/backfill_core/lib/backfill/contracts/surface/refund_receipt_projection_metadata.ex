# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.RefundReceiptProjectionMetadata do
  @moduledoc """
  Shared refund receipt list and dataset metadata derived from refund receipt projections.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.RefundReceiptProjections
  require ProjectionSupport

  @status_values ~w(pending succeeded failed canceled)

  @list_fields [
    %{path: :refund_date, label: "Date", sortable: true, default_visible: true, width: "w-28"},
    %{
      path: :document_number,
      label: "Doc #",
      sortable: true,
      default_visible: true,
      width: "w-32"
    },
    %{path: :customer_name, label: "Customer", sortable: true, default_visible: true},
    %{
      path: :total_amount,
      label: "Amount",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right
    },
    %{path: :reason, label: "Reason", default_visible: true, width: "w-32"},
    %{path: :status, label: "Status", sortable: true, default_visible: true, width: "w-24"},
    %{
      path: :net_amount,
      label: "Net Amount",
      sortable: true,
      default_visible: false,
      width: "w-28",
      align: :right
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
    projection_module: RefundReceiptProjections,
    list_fields: @list_fields,
    status_filter_values: @status_values
  )

  _ = @list_fields
end
