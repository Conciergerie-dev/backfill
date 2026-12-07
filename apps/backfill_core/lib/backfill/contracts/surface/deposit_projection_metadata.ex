# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.DepositProjectionMetadata do
  @moduledoc """
  Shared deposit list and dataset metadata derived from deposit projections.
  """

  alias Backfill.Contracts.Surface.DepositProjections
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @statuses ~w(pending deposited void)

  @list_fields [
    %{
      id: "deposit_date",
      projection_path: :deposit_date,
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
      id: "deposit_id",
      projection_path: :deposit_id,
      source_path: :source_id,
      label: "Deposit ID",
      default_visible: false,
      width: "w-32"
    },
    %{
      id: "deposit_to_account_id",
      projection_path: :deposit_to_account_id,
      label: "Account",
      sortable: true,
      default_visible: true
    },
    %{
      id: "line_count",
      label: "Items",
      default_visible: true,
      width: "w-16",
      align: :right,
      schema: %{"type" => "integer"}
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
    %{
      id: "currency",
      projection_path: :currency,
      default_visible: false,
      width: "w-20"
    },
    %{
      id: "status",
      projection_path: :status,
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-24",
      schema: %{"type" => "string", "enum" => @statuses}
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
    projection_module: DepositProjections,
    list_fields: @list_fields,
    status_filter_values: @statuses
  )

  _ = @list_fields
end
