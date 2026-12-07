# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DepositMutationInventoryTest do
  use ExUnit.Case, async: true

  @ordinary_rest [
    {"POST", "/v1/deposits", :create},
    {"PUT", "/v1/deposits/:id", :update},
    {"DELETE", "/v1/deposits/:id", :delete}
  ]

  @nonordinary_dispositions [
    {:connector_ingestion, :removed_executable_runtime},
    {:connector_webhook, :removed_executable_runtime},
    {:quarantine_replay, :legacy_unsupported_shared_replay_lane},
    {:inbox_quarantine_replay, :legacy_unsupported_shared_replay_lane},
    {:extension_sdk_create, :removed_executable_runtime},
    {:extension_sdk_update, :removed_executable_runtime},
    {:extension_sdk_delete, :removed_executable_runtime},
    {:generic_void_tombstone, :inseparable_ordinary_delete_lifecycle},
    {:bank_deposit_automation, :not_a_deposit_resource_mutation},
    {:bank_deposit_invoice_matcher, :not_a_deposit_resource_mutation},
    {:internal_workers, :no_direct_deposit_mutation_host}
  ]

  test "ordinary REST mutation routes are exactly create, update, and delete" do
    routes =
      BackfillWeb.Router
      |> Phoenix.Router.routes()
      |> Enum.filter(fn route ->
        route.path =~ "/v1/deposits" and String.downcase(to_string(route.verb)) != "get"
      end)
      |> Enum.map(&{String.upcase(to_string(&1.verb)), &1.path, &1.plug_opts})
      |> Enum.sort()

    assert routes == Enum.sort(@ordinary_rest)

    router = File.read!("lib/backfill_web/router.ex")

    assert router =~
             ~r|scope "/v1".*?pipe_through\(\[:api, :api_auth\]\).*?# Deposits.*?post\("/deposits".*?put\("/deposits/:id".*?delete\("/deposits/:id"|s

    controller = File.read!("lib/backfill_web/controllers/api/deposits/controller.ex")

    for action <- ~w(create update delete) do
      assert controller =~ ~s|def #{action}(conn,|
    end

    assert controller =~ "DepositWorkflow.process"
    assert controller =~ "actor = conn.assigns.actor"
    assert controller =~ "actor: actor"
    assert controller =~ "actor: actor, tenant: tenant_id"
    refute controller =~ "authorize?: false"
  end

  test "authenticated LiveView save is the sole create, update, and void lifecycle event" do
    source = File.read!("lib/backfill_web/live/canonical/deposit_live.ex")
    router = File.read!("lib/backfill_web/router.ex")

    assert router =~
             ~r|live_session :authenticated.*?live\("/deposits".*?Canonical\.DepositLive|s

    mutation_events =
      Regex.scan(
        ~r/def handle_event\("(save|create_deposit|update_deposit|delete_deposit|void_deposit)"/,
        source,
        capture: :all_but_first
      )
      |> List.flatten()

    assert mutation_events == ["save"]
    assert source =~ ~r/\{:new, _\}\s*->\s*create_deposit\(/s
    assert source =~ ~r/\{:edit, _\}\s*->\s*update_deposit\(/s
    assert source =~ ~r/\{:edit, "void"\}\s*->\s*void_deposit\(/s
    assert source =~ "defp create_deposit("
    assert source =~ "defp update_deposit("
    assert source =~ "defp void_deposit("

    assert File.read!("lib/backfill_web/live/canonical/deposit_live/editor_form.ex") =~
             ~s|phx-auto-recover="recover"|

    assert source =~ "actor = socket.assigns[:actor]"
    assert source =~ "DepositWorkflow.process"
    assert source =~ "DepositWorkflow.perform_action"
    refute source =~ "DepositWorkflow.delete("
    refute source =~ "DepositWorkflow.void("
    refute source =~ "authorize?: false"
  end

  test "all direct Deposit workflow callers are inventoried ordinary surfaces" do
    direct_callers =
      (Path.wildcard("lib/**/*.ex") ++ Path.wildcard("../backfill_core/lib/**/*.ex"))
      |> Enum.filter(fn path ->
        File.read!(path) =~ ~r/DepositWorkflow\.(?:process|perform_action|update|delete)\(/
      end)
      |> Enum.sort()

    assert direct_callers ==
             Enum.sort([
               "lib/backfill_web/controllers/api/deposits/controller.ex",
               "lib/backfill_web/live/canonical/deposit_live.ex"
             ])
  end

  test "the inventory classifies indirect and retired deposit mutation paths" do
    assert @nonordinary_dispositions == [
             {:connector_ingestion, :removed_executable_runtime},
             {:connector_webhook, :removed_executable_runtime},
             {:quarantine_replay, :legacy_unsupported_shared_replay_lane},
             {:inbox_quarantine_replay, :legacy_unsupported_shared_replay_lane},
             {:extension_sdk_create, :removed_executable_runtime},
             {:extension_sdk_update, :removed_executable_runtime},
             {:extension_sdk_delete, :removed_executable_runtime},
             {:generic_void_tombstone, :inseparable_ordinary_delete_lifecycle},
             {:bank_deposit_automation, :not_a_deposit_resource_mutation},
             {:bank_deposit_invoice_matcher, :not_a_deposit_resource_mutation},
             {:internal_workers, :no_direct_deposit_mutation_host}
           ]

    quarantine = File.read!("../backfill_core/lib/backfill/quarantine.ex")
    inbox = File.read!("lib/backfill_web/live/inbox/task_actions.ex")
    resource = File.read!("../backfill_core/lib/backfill/resources/finance/deposit.ex")
    tombstone = File.read!("../backfill_core/lib/backfill/changes/tombstone_after_void.ex")

    bank_factory =
      File.read!("../backfill_core/lib/backfill/inbound/finance/linked_document_factory.ex")

    bank_reactor =
      File.read!("../backfill_core/lib/backfill/inbound/finance/bank_transaction_reactor.ex")

    bank_service =
      File.read!("../backfill_core/lib/backfill/finance/bank_transaction_mutation_service.ex")

    matcher = File.read!("../backfill_core/lib/backfill/matching/invoice_matcher.ex")

    assert quarantine =~ ~s|"deposit" => Backfill.Inbound.Finance.DepositWorkflow|
    assert quarantine =~ "workflow_module.process"
    assert inbox =~ "Quarantine.retry!"
    assert inbox =~ "Quarantine.resubmit!"

    assert resource =~
             ~s|{Backfill.Changes.TombstoneAfterVoid, document_type: "finance.deposit"}|

    assert tombstone =~ "Tombstone.create_and_reverse"

    assert bank_factory =~ ":linked_document_factory_retired"
    assert bank_factory =~ "def document_type_for(type) when type in @deposit_types, do: :deposit"
    assert bank_reactor =~ "BankTransactionMutationService.post"
    assert bank_service =~ "DepositWorkflow"
    assert bank_service =~ "deposit_plan"
    refute bank_factory =~ "DepositWorkflow"
    refute bank_reactor =~ "DepositWorkflow"

    assert matcher =~ "BankTransactionMutationService.apply_to_invoices"
    refute matcher =~ "DepositWorkflow"

    direct_worker_hosts =
      "../backfill_core/lib/backfill/workers/**/*.ex"
      |> Path.wildcard()
      |> Enum.filter(fn path ->
        source = File.read!(path)

        source =~ "DepositWorkflow" or
          source =~ "Backfill.Resources.Finance.Deposit"
      end)

    assert direct_worker_hosts == []
  end
end
