# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BillPaymentMutationInventoryTest do
  use ExUnit.Case, async: true

  @ordinary_rest [
    {"POST", "/v1/bill_payments", :create},
    {"PUT", "/v1/bill_payments/:id", :update},
    {"DELETE", "/v1/bill_payments/:id", :delete}
  ]

  @nonordinary_dispositions [
    {:connector_ingestion, :removed_executable_runtime},
    {:connector_webhook, :removed_executable_runtime},
    {:selected_bill_matcher_application, :covered_authenticated_bank_lane},
    {:quarantine_replay, :legacy_unsupported_shared_replay_lane},
    {:void_tombstone_change, :inseparable_ordinary_lifecycle}
  ]

  test "ordinary REST mutations are complete and use authenticated command identity" do
    routes =
      BackfillWeb.Router
      |> Phoenix.Router.routes()
      |> Enum.filter(fn route ->
        route.path =~ "/v1/bill_payments" and String.downcase(to_string(route.verb)) != "get"
      end)
      |> Enum.map(&{String.upcase(to_string(&1.verb)), &1.path, &1.plug_opts})
      |> Enum.sort()

    assert routes == Enum.sort(@ordinary_rest)

    router = File.read!("lib/backfill_web/router.ex")

    assert router =~
             ~r|scope "/v1".*?pipe_through\(\[:api, :api_auth\]\).*?bill_payments|s

    controller =
      File.read!("lib/backfill_web/controllers/api/bill_payments/controller.ex")

    assert controller =~ "BillPaymentWorkflow.process"
    assert controller =~ "BillPaymentWorkflow.delete(tenant"
    assert controller =~ "H.command_idempotency_key"
    refute controller =~ "BillPaymentWorkflow.update("
    refute controller =~ "BillPaymentWorkflow.delete(record"
  end

  test "routed LiveView create is authenticated, recoverable, and workflow-backed" do
    source = File.read!("lib/backfill_web/live/canonical/bill_payment_live.ex")
    form = File.read!("lib/backfill_web/live/canonical/bill_payment_live/form.ex")
    router = File.read!("lib/backfill_web/router.ex")

    assert router =~
             ~r|live_session :authenticated.*?live\("/bill-payments".*?BillPaymentLive|s

    assert source =~ ~s|handle_event("save",|
    assert source =~ ~s|handle_event("recover",|

    assert source =~
             ~r/DocumentFormHelpers\.recover_form\(\s*socket,\s*params,\s*:bill_payment_form_command,/

    assert form =~ "BillPaymentWorkflow.process"
    assert form =~ "actor_provenance: provenance"
    refute form =~ "System.system_time"
  end

  test "every encountered nonordinary producer retains an explicit disposition" do
    matcher = File.read!("../backfill_core/lib/backfill/matching/bill_matcher.ex")
    quarantine = File.read!("../backfill_core/lib/backfill/quarantine.ex")
    tombstone = File.read!("../backfill_core/lib/backfill/changes/tombstone_after_void.ex")

    workflow =
      File.read!("../backfill_core/lib/backfill/inbound/finance/bill_payment_workflow.ex")

    assert @nonordinary_dispositions == [
             {:connector_ingestion, :removed_executable_runtime},
             {:connector_webhook, :removed_executable_runtime},
             {:selected_bill_matcher_application, :covered_authenticated_bank_lane},
             {:quarantine_replay, :legacy_unsupported_shared_replay_lane},
             {:void_tombstone_change, :inseparable_ordinary_lifecycle}
           ]

    refute File.exists?("../backfill_core/lib/backfill/platform/handlers.ex")
    assert matcher =~ "BankTransactionMutationService.apply_to_vendor_bill"
    refute matcher =~ "BillPaymentWorkflow.process"
    refute matcher =~ "update_payment_balance"
    assert quarantine =~ ~s|"bill_payment" => Backfill.Inbound.Finance.BillPaymentWorkflow|
    assert workflow =~ "classified nonordinary hosts"
    assert tombstone =~ "provenance_bill_payment_writer?"
  end
end
