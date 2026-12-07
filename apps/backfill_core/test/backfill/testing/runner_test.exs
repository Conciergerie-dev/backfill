# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.RunnerTest do
  use Backfill.DataCase, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  import Ecto.Query

  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, LedgerMutationGroup}
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.Resources.QuarantineRecord
  alias Backfill.Testing.{Company, Runner, Scenario}

  test "provisions a company and runs GL documents through workflows and policy jobs" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")

    evidence_dir =
      Path.join(System.tmp_dir!(), "scenario-run-#{System.unique_integer([:positive])}")

    assert {:ok, result} =
             Runner.run(scenario,
               run_id: Ecto.UUID.generate(),
               evidence_dir: evidence_dir
             )

    tenant = result.context.tenant
    assert tenant.functional_currency == "USD"
    assert tenant.currency_capability == :single_currency
    assert tenant.onboarding_step == :complete
    assert result.context.aliases["tenant"].onboarding_step == :complete
    assert String.starts_with?(tenant.slug, Runner.scenario_slug_prefix())
    assert result.evidence["status"] == "passed"
    assert result.evidence["metadata"]["aliases"]["june_invoice"]["document_id"]
    assert File.exists?(result.paths.manifest)
    assert result.context.aliases["june_close"].books_closed_through == ~D[2026-06-30]

    assert {:ok, company_summary} = Company.inspect_company(tenant.id)
    assert company_summary.tenant_id == tenant.id
    assert Enum.any?(Company.list(), &(&1.tenant_id == tenant.id))

    Repo.with_tenant(tenant.id, fn ->
      assert Repo.aggregate(
               from(version in CanonicalVersion, where: version.tenant_id == ^tenant.id),
               :count,
               :id
             ) == 2

      assert Repo.aggregate(
               from(version in CanonicalVersion,
                 where:
                   version.tenant_id == ^tenant.id and
                     version.provenance_coverage_state == :covered
               ),
               :count,
               :id
             ) == 1

      assert Repo.aggregate(
               from(version in CanonicalVersion,
                 where:
                   version.tenant_id == ^tenant.id and
                     version.provenance_coverage_state == :unsupported
               ),
               :count,
               :id
             ) == 1

      assert Repo.aggregate(
               from(mutation in CanonicalMutation, where: mutation.tenant_id == ^tenant.id),
               :count,
               :id
             ) == 1

      assert Repo.one(
               from(group in LedgerMutationGroup,
                 where: group.tenant_id == ^tenant.id,
                 select: group.status
               )
             ) == :committed

      assert Repo.aggregate(
               from(entry in JournalEntry, where: entry.tenant_id == ^tenant.id),
               :count,
               :id
             ) == 2
    end)

    assert Repo.exists?(
             from(job in Oban.Job,
               where: fragment("?->>'tenant_id'", job.args) == ^tenant.id
             )
           )

    assert :ok = Company.destroy(tenant.id)
    refute Enum.any?(Company.list(), &(&1.tenant_id == tenant.id))

    refute Repo.exists?(
             from(job in Oban.Job,
               where: fragment("?->>'tenant_id'", job.args) == ^tenant.id
             )
           )
  end

  test "returns an error when an audit invariant fails" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")
    data = Map.put(scenario.data, "assertions", ["unknown.required_invariant"])
    scenario = %{scenario | data: data, hash: Scenario.hash(data)}

    evidence_dir =
      Path.join(System.tmp_dir!(), "scenario-audit-failure-#{System.unique_integer([:positive])}")

    assert {:error, {:audit_failed, ["unknown.required_invariant"]}, result} =
             Runner.run(scenario,
               run_id: Ecto.UUID.generate(),
               evidence_dir: evidence_dir
             )

    assert result.evidence["status"] == "failed"
    assert :ok = Company.destroy(result.context.tenant.id)
  end

  test "fails when a step expected to quarantine succeeds" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")
    [first_step | remaining_steps] = scenario.data["steps"]
    steps = [Map.put(first_step, "expect", "quarantine") | remaining_steps]
    data = Map.put(scenario.data, "steps", steps)
    scenario = %{scenario | data: data, hash: Scenario.hash(data)}

    evidence_dir =
      Path.join(
        System.tmp_dir!(),
        "scenario-quarantine-miss-#{System.unique_integer([:positive])}"
      )

    assert {:error, {:expected_quarantine_not_observed, "connection.create"}, result} =
             Runner.run(scenario,
               run_id: Ecto.UUID.generate(),
               evidence_dir: evidence_dir
             )

    assert result.evidence["status"] == "failed"
    assert :ok = Company.destroy(result.context.tenant.id)
  end

  test "expected quarantine records do not fail the unexpected-quarantine audit" do
    assert {:ok, scenario} = Scenario.load_id("service_company_usd")
    [connection_step | _remaining_steps] = scenario.data["steps"]

    invalid_invoice_step = %{
      "use" => "invoice.issue",
      "as" => "expected_quarantine",
      "expect" => "quarantine",
      "input" => %{
        "invoice_id" => "invalid-${run.id}",
        "connection_id" => "${primary_connection.id}",
        "currency" => "USD",
        "issued_at" => "2026-06-15T12:00:00Z",
        "lines" => []
      }
    }

    data =
      scenario.data
      |> Map.put("steps", [connection_step, invalid_invoice_step])
      |> Map.put("assertions", ["operations.no_unexpected_quarantine"])

    scenario = %{scenario | data: data, hash: Scenario.hash(data)}

    evidence_dir =
      Path.join(
        System.tmp_dir!(),
        "scenario-expected-quarantine-#{System.unique_integer([:positive])}"
      )

    assert {:ok, result} = Runner.run(scenario, evidence_dir: evidence_dir)

    quarantine_id = result.context.aliases["expected_quarantine"].quarantine_id

    assert Repo.with_tenant(result.context.tenant.id, fn ->
             Repo.get(QuarantineRecord, quarantine_id)
           end)

    assert %{
             "status" => "passed",
             "actual" => %{
               "expected_quarantines" => 1,
               "unexpected_quarantines" => 0
             }
           } =
             Enum.find(
               result.evidence["checks"],
               &(&1["id"] == "operations.no_unexpected_quarantine")
             )

    assert :ok = Company.destroy(result.context.tenant.id)
  end
end
