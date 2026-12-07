# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.VendorCreditMutationInventoryTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.ListConfigs.VendorCreditListConfig

  @ordinary_rest [
    {"POST", "/v1/vendor_credits", :create},
    {"PUT", "/v1/vendor_credits/:id", :update},
    {"DELETE", "/v1/vendor_credits/:id", :delete}
  ]

  @nonordinary_dispositions [
    {:connector_ingestion, :removed_executable_runtime},
    {:connector_webhook, :removed_executable_runtime},
    {:opening_balance_execution, :covered_shared_opening_balance_lane},
    {:before_save_extensions, :native_dependency_attestation},
    {:after_save_extensions, :removed_executable_runtime},
    {:quarantine_replay, :legacy_unsupported_shared_replay_lane},
    {:application_service_writes, :retired_unrouted},
    {:application_service_reads, :read_projection_only},
    {:matcher, :no_vendor_credit_command_host_encountered},
    {:totals_backfill, :nonposting_rollup_lane}
  ]

  test "ordinary REST mutation routes are complete and use the authenticated API pipeline" do
    routes =
      BackfillWeb.Router
      |> Phoenix.Router.routes()
      |> Enum.filter(fn route ->
        route.path =~ "/v1/vendor_credits" and String.downcase(to_string(route.verb)) != "get"
      end)
      |> Enum.map(&{String.upcase(to_string(&1.verb)), &1.path, &1.plug_opts})
      |> Enum.sort()

    assert routes == Enum.sort(@ordinary_rest)

    router = File.read!("lib/backfill_web/router.ex")
    assert router =~ ~r|scope "/v1".*?pipe_through\(\[:api, :api_auth\]\).*?vendor_credits|s

    controller = File.read!("lib/backfill_web/controllers/api/vendor_credits/controller.ex")
    assert controller =~ "VendorCreditWorkflow.process"
    assert controller =~ "VendorCreditWorkflow.perform_action"
    assert controller =~ "actor_provenance"
    refute controller =~ "VendorCreditWorkflow.update("
    refute controller =~ "VendorCreditWorkflow.delete("
  end

  test "authenticated LiveViews cover form, lifecycle, bulk, apply, and unapply commands" do
    source = File.read!("lib/backfill_web/live/canonical/vendor_credit_live.ex")
    application = File.read!("lib/backfill_web/live/canonical/apply_vendor_credit_live.ex")
    router = File.read!("lib/backfill_web/router.ex")

    assert router =~
             ~r|live_session :authenticated.*?live\("/vendor-credits".*?VendorCreditLive|s

    assert router =~
             ~r|live_session :authenticated.*?live\("/vendor-credits/:id/apply".*?ApplyVendorCreditLive|s

    for event <-
          ~w(save submit_vendor_credit approve_vendor_credit reject_vendor_credit
             void_vendor_credit delete_vendor_credit) do
      assert source =~ ~s|handle_event("#{event}",|
    end

    assert source =~ "VendorCreditWorkflow.process"
    assert source =~ "VendorCreditWorkflow.perform_action"
    assert source =~ "VendorCreditWorkflow.post"
    assert source =~ "VendorCreditWorkflow.perform_bulk_action"

    assert source =~
             ~r/DocumentFormHelpers\.recover_form\(\s*socket,\s*params,\s*:vendor_credit_form_command,/

    refute source =~ "Procurement.submit_vendor_credit("
    refute source =~ "Procurement.approve_vendor_credit("
    refute source =~ "Procurement.reject_vendor_credit("
    refute source =~ "Procurement.void_vendor_credit("

    assert application =~ "VendorCreditWorkflow.apply_credit"
    assert application =~ "VendorCreditWorkflow.unapply_credit"
    refute application =~ "VendorCreditApplicationService.apply_credit"
    refute application =~ "VendorCreditApplicationService.unapply_credit"

    assert Enum.map(VendorCreditListConfig.bulk_actions(), & &1.id) == ["void"]
  end

  test "encountered nonordinary hosts keep explicit cover, reject, or retire dispositions" do
    opening_balance =
      File.read!("../backfill_core/lib/backfill/finance/opening_balance_service.ex")

    adapter =
      File.read!("../backfill_core/lib/backfill/provenance/adapters/vendor_credit.ex")

    quarantine = File.read!("../backfill_core/lib/backfill/quarantine.ex")

    application =
      File.read!("../backfill_core/lib/backfill/finance/vendor_credit_application_service.ex")

    matcher_files =
      "../backfill_core/lib/backfill/matching/**/*.ex"
      |> Path.wildcard()
      |> Enum.map_join("\n", &File.read!/1)

    totals = File.read!("../backfill_core/lib/backfill/platform/totals_rollup_backfill.ex")

    assert @nonordinary_dispositions == [
             {:connector_ingestion, :removed_executable_runtime},
             {:connector_webhook, :removed_executable_runtime},
             {:opening_balance_execution, :covered_shared_opening_balance_lane},
             {:before_save_extensions, :native_dependency_attestation},
             {:after_save_extensions, :removed_executable_runtime},
             {:quarantine_replay, :legacy_unsupported_shared_replay_lane},
             {:application_service_writes, :retired_unrouted},
             {:application_service_reads, :read_projection_only},
             {:matcher, :no_vendor_credit_command_host_encountered},
             {:totals_backfill, :nonposting_rollup_lane}
           ]

    refute File.exists?("../backfill_core/lib/backfill/platform/handlers.ex")
    assert opening_balance =~ "VendorCredit"
    assert adapter =~ "NativeDependencyEvidence.attest"
    refute adapter =~ "HookChange"

    hook_contract =
      File.read!("../backfill_core/lib/backfill/provenance/hook_execution_evidence.ex")

    assert hook_contract =~ "def authenticates_stored?"
    refute hook_contract =~ "after_save_hook_legacy_unsupported"
    assert quarantine =~ ~s|"vendor_credit" => Backfill.Inbound.Finance.VendorCreditWorkflow|
    assert application =~ "def get_applications"
    refute matcher_files =~ "VendorCredit"
    assert totals =~ "vendor_credit: VendorCredit"
  end

  test "production callers avoid the legacy credit application service and direct web writes" do
    source_files =
      ["lib/**/*.ex", "../backfill_core/lib/**/*.ex"]
      |> Enum.flat_map(&Path.wildcard/1)

    direct_application_calls =
      Enum.filter(source_files, fn path ->
        source = File.read!(path)

        path !=
          "../backfill_core/lib/backfill/finance/vendor_credit_application_service.ex" and
          (source =~ "VendorCreditApplicationService.apply_credit" or
             source =~ "VendorCreditApplicationService.unapply_credit")
      end)

    assert direct_application_calls == []

    for path <- [
          "lib/backfill_web/controllers/api/vendor_credits/controller.ex",
          "lib/backfill_web/live/canonical/vendor_credit_live.ex",
          "lib/backfill_web/live/canonical/apply_vendor_credit_live.ex"
        ] do
      source = File.read!(path)
      refute source =~ "Procurement.create_vendor_credit("
      refute source =~ "Ash.Changeset.for_create(:ingest"
      refute source =~ "Ash.Changeset.for_update(:update_application_balance"
    end
  end
end
