# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.ExpenseProjectionMetadata do
  @moduledoc """
  Shared expense list and dataset metadata derived from expense projections.

  `merchant`, `payment_account`, `approval_status`, and `inserted_at` remain
  compatibility fields for current list and dataset consumers while the
  canonical contract settles on the richer nested expense authority.
  """

  alias Backfill.Contracts.Surface.ExpenseProjections
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @approval_statuses ~w(draft pending_approval approved rejected void)

  @list_fields [
    %{
      id: "expense_date",
      projection_path: :expense_date,
      label: "Date",
      sortable: true,
      default_visible: true,
      width: "w-28"
    },
    %{
      id: "merchant",
      label: "Merchant",
      sortable: true,
      default_visible: true,
      schema: %{"type" => "string"}
    },
    %{
      id: "description",
      projection_path: :description,
      label: "Description",
      default_visible: true
    },
    %{
      id: "payment_account",
      label: "Paid From",
      sortable: false,
      default_visible: true,
      width: "w-36",
      schema: %{"type" => "string"}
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
      id: "approval_status",
      label: "Status",
      sortable: true,
      default_visible: true,
      width: "w-24",
      schema: %{"type" => "string", "enum" => @approval_statuses}
    },
    %{
      id: "payment_method",
      projection_path: :payment_method,
      label: "Payment Method",
      default_visible: false,
      width: "w-32"
    },
    %{
      id: "payment_method_type",
      projection_path: :payment_method_type,
      label: "Payment Method Type",
      default_visible: false,
      width: "w-32"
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
      id: "inserted_at",
      label: "Created",
      sortable: true,
      default_visible: false,
      width: "w-32",
      schema: %{"type" => "string", "format" => "date-time"}
    }
  ]

  ProjectionSupport.define_metadata(
    projection_module: ExpenseProjections,
    list_fields: @list_fields,
    status_filter_values: @approval_statuses
  )

  _ = @list_fields
end
