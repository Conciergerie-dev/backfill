# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ExpenseProvenanceConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Backfill.Inbound.Finance.ExpenseWorkflow
  alias Backfill.Provenance.{ExpenseWriter, MutationContext, MutationEventContext}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}
  alias Backfill.Resources.Finance.Expense
  alias Backfill.TenantsFixtures
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    on_exit(fn -> Sandbox.checkin(Repo) end)
  end

  @tag :production_shaped
  test "two database connections delivering the same event converge on one effect" do
    tenant = TenantsFixtures.tenant_fixture()

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "expense-concurrency-#{System.unique_integer([:positive])}",
          label: "Concurrent expenses",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    context =
      MutationContext.for_system(tenant.id,
        executor_id: "expense-provenance-concurrency-test",
        executor_version: "v1",
        executor_digest: String.duplicate("c", 64),
        idempotency_scope: "expense-provenance-concurrency-test",
        idempotency_key: Ecto.UUID.generate()
      )

    event =
      MutationEventContext.new!(context,
        group_ordinal: 1,
        event_idempotency_key: "event-1"
      )

    payload = %{
      "expense_id" => "expense-#{System.unique_integer([:positive])}",
      "connection_id" => connection.id,
      "amount" => "100.00",
      "currency" => "USD",
      "expense_date" => "2026-07-01",
      "status" => "approved"
    }

    try do
      results =
        1..2
        |> Enum.map(fn _index ->
          Task.async(fn ->
            :ok = Sandbox.checkout(Repo, sandbox: false)

            try do
              ExpenseWorkflow.process(tenant, payload,
                mutation_context: context,
                mutation_event: event,
                finalize_mutation_group?: false,
                quarantine?: false
              )
            after
              Sandbox.checkin(Repo)
            end
          end)
        end)
        |> Task.await_many(15_000)

      assert [{:ok, first}, {:ok, second}] = results
      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id
      assert first.mutation_id == second.mutation_id

      Repo.with_tenant(tenant.id, fn ->
        assert count_for_tenant(Expense, tenant.id) == 1
        assert count_for_tenant(CanonicalVersion, tenant.id) == 1
        assert count_for_tenant(CanonicalMutation, tenant.id) == 1
        assert count_for_tenant(LedgerMutationGroup, tenant.id) == 1
      end)

      assert Repo.one(
               from(job in Oban.Job,
                 where:
                   fragment("?->>'tenant_id' = ?", job.args, ^tenant.id) and
                     job.worker == "Backfill.Workers.RunPoliciesWorker",
                 select: count(job.id)
               )
             ) == 1

      assert {:ok, %LedgerMutationGroup{status: :committed}} =
               ExpenseWriter.finalize_group(context, :committed)
    after
      TenantsFixtures.delete_committed_tenant!(tenant.id)
    end
  end

  @tag :production_shaped
  test "two changed events on one base serialize to one winner and one stale rejection" do
    tenant = TenantsFixtures.tenant_fixture()

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "expense-stale-base-#{System.unique_integer([:positive])}",
          label: "Concurrent expense updates",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    payload = payload(connection.id, "100.00")
    initial_context = context(tenant.id, "initial")

    initial_event =
      MutationEventContext.new!(initial_context,
        group_ordinal: 1,
        event_idempotency_key: "initial"
      )

    try do
      assert {:ok, initial} =
               ExpenseWorkflow.process(tenant, payload,
                 mutation_context: initial_context,
                 mutation_event: initial_event,
                 finalize_mutation_group?: true,
                 quarantine?: false
               )

      base =
        Repo.with_tenant(tenant.id, fn ->
          Repo.get!(CanonicalVersion, initial.document_version_id)
        end)

      base_hash = base.canonical_content_hash

      attempts =
        [{"winner-a", "125.00"}, {"winner-b", "150.00"}]
        |> Enum.map(fn {key, amount} ->
          group_context = context(tenant.id, key)

          mutation_event =
            MutationEventContext.new!(group_context,
              group_ordinal: 1,
              event_idempotency_key: key,
              expected_base_version_id: base.id,
              expected_base_content_hash: base_hash
            )

          Task.async(fn ->
            :ok = Sandbox.checkout(Repo, sandbox: false)

            try do
              ExpenseWorkflow.process(tenant, Map.put(payload, "amount", amount),
                mutation_context: group_context,
                mutation_event: mutation_event,
                finalize_mutation_group?: true,
                quarantine?: false
              )
            after
              Sandbox.checkin(Repo)
            end
          end)
        end)
        |> Task.await_many(15_000)

      assert Enum.count(attempts, &match?({:ok, _result}, &1)) == 1
      assert Enum.count(attempts, &match?({:error, _reason}, &1)) == 1

      Repo.with_tenant(tenant.id, fn ->
        assert count_for_tenant(CanonicalVersion, tenant.id) == 2
        assert count_for_tenant(CanonicalMutation, tenant.id) == 3

        assert LedgerMutationGroup
               |> where([group], group.tenant_id == ^tenant.id and group.status == :failed)
               |> Repo.aggregate(:count, :id) == 1

        assert CanonicalMutation
               |> where(
                 [mutation],
                 mutation.tenant_id == ^tenant.id and mutation.outcome == :rejected
               )
               |> Repo.aggregate(:count, :id) == 1
      end)

      assert Repo.one(
               from(job in Oban.Job,
                 where:
                   fragment("?->>'tenant_id' = ?", job.args, ^tenant.id) and
                     job.worker == "Backfill.Workers.RunPoliciesWorker",
                 select: count(job.id)
               )
             ) == 2
    after
      TenantsFixtures.delete_committed_tenant!(tenant.id)
    end
  end

  defp count_for_tenant(resource, tenant_id) do
    resource
    |> where([record], record.tenant_id == ^tenant_id)
    |> Repo.aggregate(:count, :id)
  end

  defp context(tenant_id, key) do
    MutationContext.for_system(tenant_id,
      executor_id: "expense-provenance-concurrency-test",
      executor_version: "v1",
      executor_digest: String.duplicate("c", 64),
      idempotency_scope: "expense-provenance-concurrency-test",
      idempotency_key: key
    )
  end

  defp payload(connection_id, amount) do
    %{
      "expense_id" => "expense-#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "amount" => amount,
      "currency" => "USD",
      "expense_date" => "2026-07-01",
      "status" => "approved"
    }
  end
end
