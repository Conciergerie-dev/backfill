# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.StepAdapterTest do
  use Backfill.DataCase, async: false

  import Backfill.TenantsFixtures

  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Testing.StepAdapter

  defmodule FailingWorker do
    use Oban.Worker, queue: :policy_dispatch, max_attempts: 1

    @impl Oban.Worker
    def perform(%Oban.Job{}), do: {:error, :scenario_failure}
  end

  defmodule SuccessfulWorker do
    use Oban.Worker, queue: :policy_dispatch

    @impl Oban.Worker
    def perform(%Oban.Job{}), do: :ok
  end

  defmodule FlakyWorker do
    use Oban.Worker, queue: :policy_dispatch, max_attempts: 2

    @impl Oban.Worker
    def perform(%Oban.Job{attempt: 1}), do: {:error, :transient_scenario_failure}
    def perform(%Oban.Job{}), do: :ok
  end

  defmodule SnoozingWorker do
    use Oban.Worker, queue: :policy_dispatch

    @impl Oban.Worker
    def perform(%Oban.Job{}), do: {:snooze, 60}
  end

  test "expense recording fails closed without a scenario run context" do
    tenant = tenant_fixture()

    assert {:error, :scenario_run_context_required} =
             StepAdapter.run(
               "expense.record",
               %{"amount" => "100.00"},
               %{tenant: tenant},
               step_index: 1
             )

    assert Repo.aggregate(CanonicalVersion, :count, :id) == 0
  end

  test "job drain fails the scenario when a job fails" do
    tenant = tenant_fixture()

    assert {:ok, _job} =
             %{"tenant_id" => tenant.id} |> FailingWorker.new() |> Oban.insert()

    assert {:error, {:oban_drain_failed, result}} =
             StepAdapter.run(
               "jobs.drain",
               %{"queue" => "policy_dispatch"},
               %{tenant: tenant}
             )

    assert result.discard == 1
    assert result.success == 0
  end

  test "job drain returns its counts when every job succeeds" do
    tenant = tenant_fixture()

    assert {:ok, result} =
             StepAdapter.run(
               "jobs.drain",
               %{"queue" => "policy_dispatch"},
               %{tenant: tenant}
             )

    assert result.failure == 0
    assert result.discard == 0
  end

  test "job drain waits for a claimed job and drains its recursive child" do
    tenant = tenant_fixture()

    assert {:ok, job} =
             %{"tenant_id" => tenant.id} |> SuccessfulWorker.new() |> Oban.insert()

    Repo.update_all(
      from(candidate in Oban.Job, where: candidate.id == ^job.id),
      set: [state: "executing"]
    )

    completion =
      Task.async(fn ->
        Process.sleep(50)

        Repo.update_all(
          from(candidate in Oban.Job, where: candidate.id == ^job.id),
          set: [state: "completed", completed_at: DateTime.utc_now()]
        )

        %{"tenant_id" => tenant.id} |> SuccessfulWorker.new() |> Oban.insert!()
      end)

    assert {:ok, result} =
             StepAdapter.run(
               "jobs.drain",
               %{"queue" => "policy_dispatch"},
               %{tenant: tenant}
             )

    child_job = Task.await(completion)
    assert result.success == 1
    assert result.pending == 0
    assert Repo.get!(Oban.Job, child_job.id).state == "completed"
  end

  test "job drain ignores failed jobs belonging to another tenant" do
    tenant = tenant_fixture()
    foreign_tenant = tenant_fixture()

    assert {:ok, _job} =
             %{"tenant_id" => foreign_tenant.id} |> FailingWorker.new() |> Oban.insert()

    assert {:ok, tenant_job} =
             %{"tenant_id" => tenant.id} |> SuccessfulWorker.new() |> Oban.insert()

    assert {:ok, result} =
             StepAdapter.run(
               "jobs.drain",
               %{"queue" => "policy_dispatch"},
               %{tenant: tenant}
             )

    assert result.success == 1
    assert result.discard == 0
    assert Repo.get!(Oban.Job, tenant_job.id).state == "completed"
  end

  test "job drain accepts a transient failure that succeeds on retry" do
    tenant = tenant_fixture()

    assert {:ok, _job} =
             %{"tenant_id" => tenant.id} |> FlakyWorker.new() |> Oban.insert()

    assert {:ok, result} =
             StepAdapter.run(
               "jobs.drain",
               %{"queue" => "policy_dispatch"},
               %{tenant: tenant}
             )

    assert result.success == 1
    assert result.failure == 0
    assert result.transient_failures == 1
  end

  test "job drain reports a snoozed tenant job without treating it as failed" do
    tenant = tenant_fixture()

    assert {:ok, _job} =
             %{"tenant_id" => tenant.id} |> SnoozingWorker.new() |> Oban.insert()

    assert {:ok, result} =
             StepAdapter.run(
               "jobs.drain",
               %{
                 "queue" => "policy_dispatch",
                 "with_recursion" => false,
                 "with_scheduled" => false
               },
               %{tenant: tenant}
             )

    assert result.snoozed == 1
    assert result.failure == 0
  end
end
