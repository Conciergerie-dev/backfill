# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SalesReceiptMutationInventoryTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.GlMutationRegistry
  alias BackfillWeb.ListConfigs.SalesReceiptListConfig

  @ordinary_rest [
    {"POST", "/v1/sales_receipts", :create},
    {"PUT", "/v1/sales_receipts/:id", :update},
    {"DELETE", "/v1/sales_receipts/:id", :delete},
    {"POST", "/v1/sales_receipts/:id/submit", :submit},
    {"POST", "/v1/sales_receipts/:id/approve", :approve},
    {"POST", "/v1/sales_receipts/:id/reject", :reject},
    {"POST", "/v1/sales_receipts/:id/void", :void}
  ]

  test "ordinary REST mutation routes are complete and use the authenticated API pipeline" do
    routes =
      BackfillWeb.Router
      |> Phoenix.Router.routes()
      |> Enum.filter(fn route ->
        route.path =~ "/v1/sales_receipts" and
          String.downcase(to_string(route.verb)) != "get"
      end)
      |> Enum.map(&{String.upcase(to_string(&1.verb)), &1.path, &1.plug_opts})
      |> Enum.sort()

    assert routes == Enum.sort(@ordinary_rest)

    assert GlMutationRegistry.sales_receipt_rest_mutators()
           |> Enum.map(&{&1.method, &1.path, &1.controller_action})
           |> Enum.sort() == Enum.sort(@ordinary_rest)

    router = File.read!("lib/backfill_web/router.ex")
    assert router =~ ~r|scope "/v1".*?pipe_through\(\[:api, :api_auth\]\).*?sales_receipts|s
  end

  test "authenticated LiveView covers every enabled ordinary action and keeps bulk disabled" do
    source = File.read!("lib/backfill_web/live/canonical/sales_receipt_live.ex")
    router = File.read!("lib/backfill_web/router.ex")

    assert router =~
             ~r|live_session :authenticated.*?live\("/sales-receipts".*?SalesReceiptLive|s

    for event <- ~w(save submit_sales_receipt approve_sales_receipt reject_sales_receipt) do
      assert source =~ ~s|handle_event("#{event}",|
    end

    assert source =~ "SalesReceiptWorkflow.process"
    assert source =~ "SalesReceiptWorkflow.perform_action"
    assert source =~ "SalesReceiptWorkflow.post"
    refute source =~ "SalesReceiptWorkflow.submit("
    refute source =~ "SalesReceiptWorkflow.approve("
    refute source =~ "SalesReceiptWorkflow.reject("
    refute source =~ "SalesReceiptWorkflow.update("
    refute source =~ "Finance.create_sales_receipt"
    refute source =~ "Finance.update_sales_receipt"
    assert SalesReceiptListConfig.bulk_actions() == []

    assert Enum.map(
             GlMutationRegistry.sales_receipt_live_view_mutators(),
             &{&1.event, &1.action, &1.workflow_function}
           ) == [
             {"save", :create, :process},
             {"save", :update, :process},
             {"submit_sales_receipt", :submit, :perform_action},
             {"submit_sales_receipt", :post, :post},
             {"approve_sales_receipt", :approve, :perform_action},
             {"reject_sales_receipt", :reject, :perform_action}
           ]
  end

  test "bank-linked and nonordinary hosts remain explicit shared-host exclusions" do
    workflow =
      File.read!("../backfill_core/lib/backfill/inbound/finance/sales_receipt_workflow.ex")

    linked =
      File.read!("../backfill_core/lib/backfill/inbound/finance/linked_document_factory.ex")

    assert(
      workflow =~ "sales_receipt_bank_linked_shared_host_required" or
        File.read!("../backfill_core/lib/backfill/provenance/adapters/sales_receipt.ex") =~
          "sales_receipt_bank_linked_shared_host_required"
    )

    assert linked =~ ":linked_document_factory_retired"
    refute linked =~ "SalesReceipt"
    refute linked =~ "bank_transaction_id"
    refute workflow =~ "ConnectorPropagation"
    refute workflow =~ "RecurringSalesReceipt"
  end
end
