# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.PaymentProjectionMetadata do
  @moduledoc """
  Shared payment list and dataset metadata derived from payment projections.
  """

  alias Backfill.Contracts.Surface.PaymentProjections
  alias Backfill.Contracts.ProjectionSupport
  require ProjectionSupport

  @list_fields [
    %{path: :occurred_at, label: "Date", sortable: true, default_visible: true, width: "w-28"},
    %{
      path: :source_id,
      label: "Number",
      sortable: true,
      default_visible: true,
      width: "w-32"
    },
    %{path: :customer_id, label: "Customer", sortable: true, default_visible: true},
    %{path: :payment_method, label: "Method", default_visible: true, width: "w-24"},
    %{path: :payment_method_type, label: "Method Type", default_visible: false, width: "w-28"},
    %{path: :amount, label: "Amount", default_visible: true, width: "w-28", align: :right},
    %{path: :currency, default_visible: false, width: "w-20"},
    %{path: :status, default_visible: true, width: "w-24"},
    %{path: :source_system, label: "Source", default_visible: false, width: "w-24"},
    %{path: :reference_number, label: "Reference", default_visible: false, width: "w-32"}
  ]

  ProjectionSupport.define_metadata(
    projection_module: PaymentProjections,
    list_fields: @list_fields
  )

  _ = @list_fields
end
