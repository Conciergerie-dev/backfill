# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.BankTransferProjectionMetadata do
  @moduledoc """
  Shared bank transfer list and dataset metadata derived from bank transfer projections.
  """

  alias Backfill.Contracts.Surface.BankTransferProjections
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @statuses ~w(draft approved void)

  @list_fields [
    %{
      id: "transfer_date",
      projection_path: :transfer_date,
      label: "Date",
      sortable: true,
      default_visible: true,
      width: "w-28"
    },
    %{
      id: "transfer_number",
      projection_path: :transfer_number,
      label: "Number",
      sortable: true,
      default_visible: true,
      width: "w-32"
    },
    %{
      id: "transfer_id",
      projection_path: :transfer_id,
      source_path: :source_id,
      label: "Transfer ID",
      default_visible: false,
      width: "w-32"
    },
    %{
      id: "from_account_id",
      projection_path: :from_account_id,
      label: "From",
      sortable: true,
      default_visible: true
    },
    %{
      id: "to_account_id",
      projection_path: :to_account_id,
      label: "To",
      sortable: true,
      default_visible: true
    },
    %{
      id: "amount",
      projection_path: :amount,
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
    },
    %{
      id: "memo",
      projection_path: :memo,
      label: "Memo",
      default_visible: false
    }
  ]

  ProjectionSupport.define_metadata(
    projection_module: BankTransferProjections,
    list_fields: @list_fields,
    status_filter_values: @statuses
  )

  _ = @list_fields
end
