# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.BillPaymentListConfig do
  @moduledoc """
  List view configuration for Bill Payments.
  """
  @behaviour BackfillWeb.ListViewConfig

  alias Backfill.Contracts.Surface.BillPaymentProjectionMetadata, as: M

  @impl true
  def columns do
    M.list_columns()
  end

  @impl true
  def default_visible_columns do
    M.default_visible_columns()
  end

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Vendor", "vendor"},
      {"Payment Method", "payment_method"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Date", "payment_date"},
      {"Vendor", "vendor"},
      {"Amount", "amount"},
      {"Status", "status"}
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
        options: [{"All Statuses", ""} | M.status_filter_options()]
      },
      %{
        type: :select,
        key: :source,
        label: "Source",
        options: [
          {"All Sources", ""},
          {"Stripe", "stripe"},
          {"QuickBooks", "qbo"},
          {"CSV", "csv"},
          {"API", "api"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    []
  end
end
