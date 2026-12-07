# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.BankTransferMutationInventoryTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.GlMutationRegistry
  alias BackfillWeb.ListConfigs.BankTransferListConfig

  @ordinary_rest [
    {"POST", "/v1/bank_transfers", :create},
    {"PUT", "/v1/bank_transfers/:id", :update},
    {"DELETE", "/v1/bank_transfers/:id", :delete}
  ]

  @nonordinary_dispositions [
    {:connector_sync_job_backed, :removed_executable_runtime},
    {:connector_webhook_nil_context, :legacy_unsupported_automation_retirement},
    {:extension_sdk_crud, :removed_executable_runtime},
    {:quarantine_replay, :legacy_unsupported_automation_retirement},
    {:bank_linked_factory_create, :delegated_authenticated_host_contract},
    {:bank_linked_worker_service, :delegated_authenticated_host_contract},
    {:bank_linked_ui_dashboard, :delegated_authenticated_host_contract},
    {:bank_linked_repost, :truthful_nonproducer_expense_only},
    {:bank_linked_unpost, :delegated_authenticated_host_contract},
    {:transfer_detector, :legacy_unsupported_heuristic_retirement},
    {:credit_card_payment_detector, :legacy_unsupported_heuristic_retirement},
    {:generic_tombstone, :legacy_unsupported_automation_retirement},
    {:bank_rule_worker, :truthful_nonproducer_categorization_only},
    {:connector_replay, :removed_executable_runtime}
  ]

  test "ordinary REST mutation routes are complete and authenticated" do
    routes =
      BackfillWeb.Router
      |> Phoenix.Router.routes()
      |> Enum.filter(fn route ->
        route.path =~ "/v1/bank_transfers" and String.downcase(to_string(route.verb)) != "get"
      end)
      |> Enum.map(&{String.upcase(to_string(&1.verb)), &1.path, &1.plug_opts})
      |> Enum.sort()

    assert routes == Enum.sort(@ordinary_rest)

    assert GlMutationRegistry.bank_transfer_rest_mutators()
           |> Enum.map(&{&1.method, &1.path, &1.controller_action})
           |> Enum.sort() == Enum.sort(@ordinary_rest)

    router = File.read!("lib/backfill_web/router.ex")
    controller = File.read!("lib/backfill_web/controllers/api/bank_transfers/controller.ex")

    assert router =~ ~r|scope "/v1".*?pipe_through\(\[:api, :api_auth\]\).*?bank_transfers|s
    assert controller =~ "BankTransferWorkflow.process"
    assert controller =~ "BankTransferWorkflow.perform_action"
    refute controller =~ "Banking.create_bank_transfer"
    refute controller =~ "Banking.update_bank_transfer"
    refute controller =~ "Banking.destroy_bank_transfer"
  end

  test "authenticated LiveView owns form, lifecycle, and bulk commands" do
    source = File.read!("lib/backfill_web/live/canonical/bank_transfer_live.ex")

    provenance =
      File.read!("lib/backfill_web/live/canonical/bank_transfer_live/provenance.ex")

    router = File.read!("lib/backfill_web/router.ex")

    assert router =~ ~r|live_session :authenticated.*?live\("/transfers".*?BankTransferLive|s

    for event <- ~w(save approve_transfer void_transfer) do
      assert source =~ ~s|handle_event("#{event}",|
    end

    assert source =~ ~s|execute_bulk_action(socket, "approve", transfers)|
    assert source =~ ~s|execute_bulk_action(socket, "void", transfers)|
    assert source =~ "BankTransferWorkflow.process"
    assert source =~ "BankTransferWorkflow.perform_action"
    assert source =~ "BankTransferWorkflow.perform_bulk_action"

    assert File.read!("lib/backfill_web/live/canonical/bank_transfer_live/editor_form.ex") =~
             ~s|phx-auto-recover="recover"|

    assert provenance =~ "TokenSalts.salt!(:bank_transfer_form_command)"
    assert source =~ "BankTransferProvenance.sign_form_command"
    refute source =~ "Banking.create_bank_transfer"
    refute source =~ "Banking.update_bank_transfer"
    refute source =~ "Banking.approve_bank_transfer"
    refute source =~ "Banking.void_bank_transfer"

    assert Enum.map(BankTransferListConfig.bulk_actions(), & &1.id) == ["approve", "void"]

    assert Enum.map(
             GlMutationRegistry.bank_transfer_live_view_mutators(),
             &{&1.event, &1.action, &1.workflow_function}
           ) == [
             {"save", :create, :process},
             {"save", :update, :process},
             {"approve_transfer", :approve, :perform_action},
             {"void_transfer", :void, :perform_action},
             {"confirm_bulk_action", :bulk_approve, :perform_bulk_action},
             {"confirm_bulk_action", :bulk_void, :perform_bulk_action}
           ]
  end

  test "native imports cannot call retired GL connector ingress" do
    ingest = File.read!("../backfill_core/lib/backfill/platform/connector_canonical_ingest.ex")
    assert ingest =~ "ingest_native_bank"
    refute ingest =~ "route.workflow.process"

    for family <- [
          :connector_sync,
          :connector_sync_job_backed,
          :connector_webhook,
          :extension_sdk
        ] do
      assert Enum.find(GlMutationRegistry.ingress_families(), &(&1.id == family)).production_disposition ==
               :disabled
    end

    refute File.exists?("../backfill_core/lib/backfill/platform/connector_sync_runner.ex")
  end

  test "every discovered nonordinary producer has a separate truthful disposition" do
    assert @nonordinary_dispositions == [
             {:connector_sync_job_backed, :removed_executable_runtime},
             {:connector_webhook_nil_context, :legacy_unsupported_automation_retirement},
             {:extension_sdk_crud, :removed_executable_runtime},
             {:quarantine_replay, :legacy_unsupported_automation_retirement},
             {:bank_linked_factory_create, :delegated_authenticated_host_contract},
             {:bank_linked_worker_service, :delegated_authenticated_host_contract},
             {:bank_linked_ui_dashboard, :delegated_authenticated_host_contract},
             {:bank_linked_repost, :truthful_nonproducer_expense_only},
             {:bank_linked_unpost, :delegated_authenticated_host_contract},
             {:transfer_detector, :legacy_unsupported_heuristic_retirement},
             {:credit_card_payment_detector, :legacy_unsupported_heuristic_retirement},
             {:generic_tombstone, :legacy_unsupported_automation_retirement},
             {:bank_rule_worker, :truthful_nonproducer_categorization_only},
             {:connector_replay, :removed_executable_runtime}
           ]

    sources = %{
      quarantine: File.read!("../backfill_core/lib/backfill/quarantine.ex"),
      linked:
        File.read!("../backfill_core/lib/backfill/inbound/finance/linked_document_factory.ex"),
      posting_worker:
        File.read!("../backfill_core/lib/backfill/workers/bank_transaction_posting_worker.ex"),
      posting_service:
        File.read!("../backfill_core/lib/backfill/finance/bank_transaction_posting_service.ex"),
      bank_accounts_live:
        File.read!("lib/backfill_web/live/bank_accounts_live/categorization.ex"),
      dashboard_live: File.read!("lib/backfill_web/live/dashboard_live.ex"),
      repost:
        File.read!("../backfill_core/lib/backfill/inbound/finance/bank_transaction_repost.ex"),
      unpost: File.read!("../backfill_core/lib/backfill/documents/bank_transaction_unposting.ex"),
      transfer_detector:
        File.read!("../backfill_core/lib/backfill/matching/transfer_detector.ex"),
      card_detector:
        File.read!("../backfill_core/lib/backfill/matching/credit_card_payment_detector.ex"),
      rule_worker:
        File.read!(
          "../backfill_core/lib/backfill/workers/bank_transaction_rule_evaluation_worker.ex"
        )
    }

    assert sources.quarantine =~
             ~s|"bank_transfer" => Backfill.Inbound.Finance.BankTransferWorkflow|

    assert sources.linked =~ ":linked_document_factory_retired"
    assert sources.posting_worker =~ "bank_transaction_posting_job_authority_missing"
    assert sources.posting_service =~ "BankTransactionMutationService.categorize_and_post"
    assert sources.bank_accounts_live =~ "categorize_and_post"
    assert sources.dashboard_live =~ "categorize_and_post"
    assert sources.repost =~ "bank_transaction_repost_authenticated_command_required"
    refute sources.repost =~ "BankTransferWorkflow"
    assert sources.unpost =~ "bank_transaction_persisted_attempt_required"
    assert sources.transfer_detector =~ "date_window_days"
    assert sources.transfer_detector =~ "persisted_transfer_pair_authority_required"
    assert sources.card_detector =~ "date_window_days"
    assert sources.card_detector =~ "persisted_credit_card_pair_authority_required"
    assert sources.rule_worker =~ "never posts transactions"

    ingress = Map.new(GlMutationRegistry.ingress_families(), &{&1.id, &1})

    for family <- [
          :connector_sync,
          :connector_webhook,
          :extension_sdk,
          :quarantine,
          :tombstone
        ] do
      refute Map.has_key?(
               Map.get(ingress[family], :covered_resource_actions, %{}),
               :bank_transfer
             )
    end

    assert ingress.bank_linked_document.covered_resource_actions.bank_transfer == [
             :create,
             :update,
             :void
           ]
  end

  test "ordinary workflow refuses payload hints that try to manufacture causation" do
    workflow =
      File.read!("../backfill_core/lib/backfill/inbound/finance/bank_transfer_workflow.ex")

    for field <-
          ~w(bank_transaction_id posting_attempt_id transfer_pair_id causation_mutation_id root_mutation_id mutation_group_id) do
      assert workflow =~ field
    end

    assert workflow =~ "bank_transfer_bank_linked_shared_host_required"
    refute workflow =~ "TransferDetector"
    refute workflow =~ "CreditCardPaymentDetector"
  end
end
