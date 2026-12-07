# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.EvidenceTest do
  use ExUnit.Case, async: true

  alias Backfill.Testing.{Evidence, EvidenceWriter, Scenario}

  test "writes valid JSON and Markdown evidence" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")

    evidence =
      "run-1"
      |> Evidence.new(scenario, started_at: ~U[2026-06-30 12:00:00Z])
      |> Evidence.add_check(%{
        id: "ledger.balanced",
        status: "passed",
        severity: "error",
        message: "debits equal credits"
      })
      |> Evidence.finish(~U[2026-06-30 12:00:01Z])

    assert :ok = Evidence.validate(evidence)
    assert evidence["status"] == "passed"

    output_dir = Path.join(System.tmp_dir!(), "evidence-#{System.unique_integer([:positive])}")
    paths = EvidenceWriter.write!(evidence, output_dir)

    assert File.exists?(paths.manifest)
    assert File.read!(paths.summary) =~ "ledger.balanced"
    assert Jason.decode!(File.read!(paths.manifest))["schema_version"] == 1
  end

  test "failed checks fail the evidence run" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")

    evidence =
      "run-2"
      |> Evidence.new(scenario)
      |> Evidence.add_check(%{
        id: "ledger.balanced",
        status: "failed",
        message: "difference 10.00"
      })
      |> Evidence.finish()

    assert evidence["status"] == "failed"
    assert :ok = Evidence.validate(evidence)
  end

  test "failed warning checks do not fail the evidence run" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")

    evidence =
      "run-warning"
      |> Evidence.new(scenario)
      |> Evidence.add_check(%{
        id: "known.limitation",
        status: "failed",
        severity: "warning",
        message: "recorded for review"
      })
      |> Evidence.finish()

    assert evidence["status"] == "passed"
    assert :ok = Evidence.validate(evidence)
  end
end
