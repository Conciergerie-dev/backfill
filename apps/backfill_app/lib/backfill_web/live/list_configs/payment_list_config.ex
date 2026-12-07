# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.PaymentListConfig do
  @moduledoc """
  List view configuration for Payments.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.PaymentProjectionMetadata, as: M
  alias Backfill.Contracts.Surface.Payment, as: C

  @impl true
  def columns,
    do:
      M.list_columns() ++
        [
          %{
            id: "inserted_at",
            label: "Created",
            sortable: true,
            default_visible: false,
            width: "w-32"
          }
        ]

  @impl true
  def default_visible_columns, do: M.default_visible_columns()

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Status", "status"},
      {"Method", "payment_method"},
      {"Month", "month"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Date", "payment_date"},
      {"Amount", "amount"},
      {"Created", "inserted_at"}
    ]
  end

  @impl true
  def default_sort do
    {"payment_date", :desc}
  end

  @impl true
  def filter_config do
    [
      %{
        type: :date_range_picker,
        from_key: :date_from,
        to_key: :date_to,
        label: "Date"
      },
      %{
        type: :select,
        key: :status,
        label: "Status",
        options: [{"All Status", ""} | C.filter_options(:status)]
      },
      %{
        type: :select,
        key: :source,
        label: "Source",
        options: [
          {"All Sources", ""},
          {"Stripe", "stripe"},
          {"Manual", "manual"},
          {"Bank", "bank"},
          {"CSV", "csv"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    [
      %{
        id: "assign_deposit_account",
        label: "Assign Deposit Account",
        icon: "hero-building-library",
        dangerous?: false
      }
    ]
  end
end
