# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.QuoteProjectionMetadata do
  @moduledoc """
  Shared quote list and dataset metadata derived from quote projections.
  """

  alias Backfill.Contracts.ProjectionSupport
  alias Backfill.Contracts.Surface.QuoteProjections
  require ProjectionSupport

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
    %{path: :status, label: "Status", sortable: true, default_visible: true, width: "w-24"},
    %{
      path: :approval_status,
      label: "Approval",
      sortable: true,
      default_visible: false,
      width: "w-28"
    },
    %{path: :expires_at, label: "Expires", sortable: true, default_visible: true, width: "w-28"},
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
    projection_module: QuoteProjections,
    list_fields: @list_fields
  )

  _ = @list_fields
end
