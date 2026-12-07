# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.PrVerificationTest do
  use ExUnit.Case, async: true

  alias Backfill.Testing.PrVerification

  test "auto profile conservatively combines migration, connector, browser, and tenancy impact" do
    selection =
      PrVerification.select([
        "apps/backfill_core/priv/repo/migrations/20260715000000_change.exs",
        "connectors/xero/src/routes/invoices.ts",
        "apps/backfill_app/lib/backfill_web/router.ex",
        "apps/backfill_core/lib/backfill/resource_rls.ex"
      ])

    assert selection["profiles"] == ["connector", "migration", "standard"]
    assert selection["suites"] == ["scenario", "migration", "connector", "browser"]
    assert "tenant_isolation_pair" in selection["scenarios"]
    assert "connector_replay_usd" in selection["scenarios"]
    assert "impact.migrations" in selection["reasons"]
    assert "impact.auth_tenancy" in selection["reasons"]
  end

  test "changes to native accounts and session tokens select authentication checks" do
    for path <- ~w(
      apps/backfill_core/lib/backfill/accounts.ex
      apps/backfill_core/lib/backfill/accounts/user_token.ex
    ) do
      selection = PrVerification.select([path])
      assert "impact.auth_tenancy" in selection["reasons"], path
      assert "browser" in selection["suites"], path
      assert "tenant_isolation_pair" in selection["scenarios"], path
    end
  end

  test "each Mercury input independently schedules the full package and persisted import check" do
    for path <- ~w(
      connectors/mercury/lib/backfill_mercury/connector.ex
      connectors/mercury/qualification/test/mercury_import_test.exs
      packages/connector-sdk/mix.exs
      apps/backfill_core/lib/backfill/connectors/imports.ex
      apps/backfill_core/lib/backfill/imports.ex
      apps/backfill_core/lib/backfill/platform/connector_sync.ex
      apps/backfill_core/lib/backfill/resources/tenant_sync_cursor.ex
      apps/backfill_core/lib/backfill/resources/finance/bank_transaction.ex
      apps/backfill_core/lib/backfill/finance/bank_transaction_mutation_service.ex
      apps/backfill_core/lib/backfill/repo.ex
      apps/backfill_core/priv/repo/migrations/change.exs
      .tool-versions VERSION mix.exs mix.lock apps/backfill_core/mix.exs config/test.exs
    ) do
      selection = PrVerification.select([path])
      assert "impact.mercury_qualification" in selection["reasons"], path

      assert [%{executable: "bash", args: ["connectors/mercury/qualification/check.sh"]}] =
               PrVerification.commands(selection, "evidence", "main")
               |> Enum.filter(&(&1.id == "PRV-CONNECTOR-001"))
    end
  end

  test "frontend-only PRs keep browser coverage and skip Mercury setup and execution" do
    selection =
      PrVerification.select([
        "apps/backfill_app/assets/css/app.css",
        "apps/backfill_app/lib/backfill_web/live/connector_diagnostics_live.ex",
        "pnpm-lock.yaml"
      ])

    assert "browser" in selection["suites"]
    refute "connector" in selection["suites"]

    refute Enum.any?(
             PrVerification.commands(selection, "evidence", "main"),
             &(&1.id == "PRV-CONNECTOR-001")
           )
  end

  test "unrelated connectors keep replay coverage and explicit qualification stays available" do
    files = ["connectors/example/mix.exs"]
    selection = PrVerification.select(files)
    assert "connector_replay_usd" in selection["scenarios"]
    refute "connector" in selection["suites"]

    for profile <- ~w(connector deep nightly) do
      assert "connector" in PrVerification.select(
               files,
               PrVerification.load_impact_map!(),
               profile
             )["suites"]
    end
  end

  test "unknown changes retain a production-path scenario instead of selecting nothing" do
    selection = PrVerification.select(["README.md"])

    assert selection["profiles"] == ["standard"]
    assert selection["suites"] == ["scenario"]
    assert selection["scenarios"] == ["service_company_usd"]
    assert selection["reasons"] == []
    assert selection["omitted_suites"] == []
    assert selection["omitted_scenarios"] == []
  end

  test "cross-cutting files select conservative autonomous suites" do
    selection =
      PrVerification.select([
        "apps/backfill_core/lib/backfill/repo.ex",
        "apps/backfill_core/lib/backfill/workers/run_policies_worker.ex",
        "config/runtime.exs",
        "mix.lock"
      ])

    assert selection["suites"] == ["scenario", "migration", "connector", "browser"]
    assert "tenant_isolation_pair" in selection["scenarios"]
    assert "impact.auth_tenancy" in selection["reasons"]
    assert "impact.background_jobs" in selection["reasons"]
    assert "impact.dependencies_config" in selection["reasons"]
  end

  test "verification records stable failure codes, focused reruns, and comparison evidence" do
    output_dir =
      Path.join(System.tmp_dir!(), "pr-verification-#{System.unique_integer([:positive])}")

    runner = fn check ->
      if check.id == "PRV-SCENARIO-SERVICE-COMPANY-USD",
        do: {"seeded failure\n", 2},
        else: {"passed\n", 0}
    end

    assert {:error, manifest} =
             PrVerification.verify(
               root: File.cwd!(),
               base: "origin/main",
               base_sha: String.duplicate("a", 40),
               head_sha: String.duplicate("b", 40),
               changed_files: ["README.md"],
               evidence_dir: output_dir,
               command_runner: runner,
               started_at: ~U[2026-07-15 12:00:00Z],
               finished_at: ~U[2026-07-15 12:00:01Z]
             )

    failed = Enum.find(manifest["checks"], &(&1["status"] == "failed"))
    assert failed["id"] == "PRV-SCENARIO-SERVICE-COMPANY-USD"
    assert failed["suggested_rerun"] =~ "backfill.test_company.verify service_company_usd"
    assert manifest["comparison"]["new_failures"] == [failed["id"]]
    assert File.read!(Path.join(output_dir, failed["log"])) == "seeded failure\n"
    assert File.read!(Path.join(output_dir, "summary.md")) =~ failed["id"]
    assert Jason.decode!(File.read!(Path.join(output_dir, "manifest.json")))["status"] == "failed"
  end

  test "flake policy rejects retries and expired quarantine" do
    policy = %{
      "reruns_allowed" => 1,
      "quarantines" => [
        %{
          "check_id" => "PRV-BROWSER-001",
          "owner" => "product-engineering",
          "reason" => "tracked defect",
          "expires" => "2026-07-14"
        }
      ]
    }

    errors = PrVerification.validate_flake_policy(policy, ~D[2026-07-15])
    assert "reruns_allowed must remain zero" in errors
    assert "PRV-BROWSER-001 quarantine expired" in errors
  end

  test "fast profile fails closed when it omits impact-selected suites" do
    output_dir =
      Path.join(System.tmp_dir!(), "pr-fast-coverage-#{System.unique_integer([:positive])}")

    assert {:error, manifest} =
             PrVerification.verify(
               root: File.cwd!(),
               base: "origin/main",
               base_sha: String.duplicate("a", 40),
               head_sha: String.duplicate("b", 40),
               changed_files: [
                 "apps/backfill_core/priv/repo/migrations/20260715000000_change.exs"
               ],
               profile: "fast",
               evidence_dir: output_dir,
               command_runner: fn _check -> {"passed\n", 0} end
             )

    coverage = Enum.find(manifest["checks"], &(&1["id"] == "PRV-COVERAGE-001"))
    assert coverage["status"] == "failed"
    assert manifest["selection"]["omitted_suites"] == ["migration", "connector"]
  end

  test "fast profile fails closed when it omits impact-selected scenarios" do
    output_dir =
      Path.join(System.tmp_dir!(), "pr-fast-scenarios-#{System.unique_integer([:positive])}")

    assert {:error, manifest} =
             PrVerification.verify(
               root: File.cwd!(),
               base: "origin/main",
               base_sha: String.duplicate("a", 40),
               head_sha: String.duplicate("b", 40),
               changed_files: ["apps/backfill_core/lib/backfill/finance/reconciliation.ex"],
               profile: "fast",
               evidence_dir: output_dir,
               command_runner: fn _check -> {"passed\n", 0} end
             )

    coverage = Enum.find(manifest["checks"], &(&1["id"] == "PRV-COVERAGE-001"))
    assert coverage["status"] == "failed"
    assert manifest["selection"]["omitted_suites"] == []
    assert manifest["selection"]["omitted_scenarios"] == ["ap_accrual_usd"]
  end

  test "owned quarantines remain visibly blocking" do
    output_dir =
      Path.join(System.tmp_dir!(), "pr-quarantine-#{System.unique_integer([:positive])}")

    policy = %{
      "reruns_allowed" => 0,
      "quarantines" => [
        %{
          "check_id" => "PRV-SCENARIO-SERVICE-COMPANY-USD",
          "owner" => "platform-accounting",
          "reason" => "tracked defect",
          "expires" => "2099-01-01"
        }
      ]
    }

    assert {:error, manifest} =
             PrVerification.verify(
               root: File.cwd!(),
               base: "origin/main",
               base_sha: String.duplicate("a", 40),
               head_sha: String.duplicate("b", 40),
               changed_files: ["README.md"],
               evidence_dir: output_dir,
               flake_policy: policy,
               command_runner: fn _check -> {"known failure\n", 1} end
             )

    quarantined = Enum.find(manifest["checks"], &(&1["status"] == "quarantined"))
    assert quarantined["quarantined"]
    assert quarantined["message"] =~ "still blocking"
    assert quarantined["id"] in manifest["comparison"]["new_failures"]
  end
end
