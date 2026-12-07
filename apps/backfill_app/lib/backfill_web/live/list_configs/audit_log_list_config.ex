# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.AuditLogListConfig do
  @moduledoc """
  List view configuration for the Audit Log page.
  """
  @behaviour BackfillWeb.ListViewConfig

  @impl true
  def columns do
    [
      %{
        id: "inserted_at",
        label: "Timestamp",
        sortable: true,
        default_visible: true,
        width: "w-44"
      },
      %{
        id: "actor_label",
        label: "User",
        sortable: false,
        default_visible: true,
        width: "w-40"
      },
      %{
        id: "action",
        label: "Action",
        sortable: true,
        default_visible: true,
        width: "w-44"
      },
      %{
        id: "resource_type",
        label: "Resource",
        sortable: true,
        default_visible: true,
        width: "w-28"
      },
      %{
        id: "summary",
        label: "Summary",
        sortable: false,
        default_visible: true
      },
      %{
        id: "ip_address",
        label: "IP Address",
        sortable: false,
        default_visible: false,
        width: "w-32"
      }
    ]
  end

  @impl true
  def default_visible_columns do
    ["inserted_at", "actor_label", "action", "resource_type", "summary"]
  end

  @impl true
  def group_options do
    [
      {"None", ""},
      {"Action", "action"},
      {"Resource Type", "resource_type"},
      {"User", "actor_label"}
    ]
  end

  @impl true
  def sort_options do
    [
      {"Timestamp", "inserted_at"},
      {"Action", "action"},
      {"Resource", "resource_type"}
    ]
  end

  @impl true
  def default_sort do
    {"inserted_at", :desc}
  end

  @impl true
  def filter_config do
    [
      %{
        type: :select,
        key: :action,
        label: "Action",
        options: [
          {"All Actions", ""},
          {"Created", "create"},
          {"Updated", "update"},
          {"Deleted", "destroy"},
          {"Settings", "settings"}
        ]
      },
      %{
        type: :select,
        key: :resource_type,
        label: "Resource",
        options: [
          {"All Resources", ""},
          {"Invoice", "invoice"},
          {"Payment", "payment"},
          {"Customer", "customer"},
          {"Vendor", "vendor"},
          {"Vendor Bill", "vendor_bill"},
          {"Expense", "expense"},
          {"Journal Entry", "journal_entry"},
          {"Connection", "tenant_connection"},
          {"Team Member", "tenant_user"},
          {"Bank Account", "bank_account"}
        ]
      }
    ]
  end

  @impl true
  def bulk_actions do
    []
  end
end
