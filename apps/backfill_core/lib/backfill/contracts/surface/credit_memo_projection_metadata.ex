# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.CreditMemoProjectionMetadata do
  @moduledoc """
  Shared credit memo list and dataset metadata derived from credit memo projections.

  `customer`, `amount_remaining`, and the display-facing `status` column remain
  compatibility fields for current list and dataset consumers while the
  canonical contract settles on the richer nested credit memo authority.
  """

  alias Backfill.Contracts.Surface.CreditMemoProjections
  alias Backfill.Contracts.Canonical.CreditMemoStatus
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @display_status_values CreditMemoStatus.display_values()

  @list_fields [
    %{
      id: "issued_at",
      projection_path: :issued_at,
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
      id: "customer",
      projection_path: :customer_id,
      label: "Customer",
      sortable: true,
      default_visible: true
    },
    %{
      id: "amount_remaining",
      label: "Remaining",
      default_visible: true,
      width: "w-28",
      align: :right,
      schema: %{"type" => "string"}
    },
    %{
      id: "total_amount",
      projection_path: :total_amount,
      label: "Amount",
      sortable: true,
      default_visible: true,
      width: "w-28",
      align: :right
    },
    %{id: "currency", projection_path: :currency, default_visible: false, width: "w-20"},
    %{
      id: "status",
      projection_path: :status,
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-24",
      enum: @display_status_values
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
    projection_module: CreditMemoProjections,
    list_fields: @list_fields,
    status_filter_values: CreditMemoStatus.display_values()
  )

  _ = @list_fields
end
