# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ListConfigs.InvoiceListConfigTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.ListConfigs.ExpenseListConfig
  alias BackfillWeb.ListConfigs.InvoiceListConfig
  alias BackfillWeb.ListConfigs.PurchaseOrderListConfig
  alias BackfillWeb.ListConfigs.QuoteListConfig
  alias BackfillWeb.ListConfigs.VendorBillListConfig

  test "status filter exposes approval status options" do
    status_filter =
      InvoiceListConfig.filter_config()
      |> Enum.find(&(&1[:key] == :status))

    assert status_filter.options == [
             {"All Status", ""},
             {"Draft", "draft"},
             {"Pending Approval", "pending_approval"},
             {"Approved", "approved"},
             {"Rejected", "rejected"},
             {"Void", "void"}
           ]
  end

  test "document status filters use the status query key" do
    for config <- [
          ExpenseListConfig,
          InvoiceListConfig,
          PurchaseOrderListConfig,
          QuoteListConfig,
          VendorBillListConfig
        ] do
      status_filter =
        config.filter_config()
        |> Enum.find(&(&1[:label] == "Status"))

      assert status_filter.key == :status
    end
  end
end
