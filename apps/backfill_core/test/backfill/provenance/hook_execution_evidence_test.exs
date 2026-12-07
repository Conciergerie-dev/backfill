# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.HookExecutionEvidenceTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Backfill.Inbound.Finance.ExpenseWorkflow
  alias Backfill.Provenance.{HookExecutionEvidence, NativeDependencyEvidence}
  alias Backfill.Provenance.{MutationContext, MutationEventContext, StoredIntegrity}
  alias Backfill.Repo

  alias Backfill.Resources.{CanonicalMutation, TenantConnection}
  alias Backfill.TenantsFixtures
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.mode(Repo, :auto)
    tenant = TenantsFixtures.tenant_fixture()

    connection =
      Ash.create!(
        TenantConnection,
        %{
          connector: "test",
          connection_id: "hook_evidence_#{System.unique_integer([:positive])}",
          label: "Hook Evidence",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    context =
      MutationContext.for_system(tenant.id,
        executor_id: "hook-evidence-test",
        executor_version: "v1",
        executor_digest: String.duplicate("e", 64),
        idempotency_scope: "hook-evidence-test",
        idempotency_key: Ecto.UUID.generate()
      )

    on_exit(fn ->
      :ok = Sandbox.mode(Repo, :auto)
      TenantsFixtures.delete_committed_tenant!(tenant.id)
      :ok = Sandbox.mode(Repo, :manual)
    end)

    %{tenant: tenant, connection: connection, context: context}
  end

  test "native writes bind the release policy to authenticated command evidence", context do
    result =
      process!(context, payload(context.connection.id), event(context.context, 1, "native"))

    mutation =
      Repo.with_tenant(context.tenant.id, fn ->
        Repo.get!(CanonicalMutation, result.mutation_id)
      end)

    assert {:ok, expected} = NativeDependencyEvidence.attest("Expense", :create)
    assert mutation.command["hook_execution"] == expected
    assert mutation.read_set["hook_execution"] == expected
    assert expected["selection"]["selection_policy"] == "native_only"
    assert expected["executions"] == []

    assert {:ok, _head} =
             StoredIntegrity.current_head(context.tenant.id, result.document_id, [
               "finance.expense"
             ])
  end

  test "stored hook evidence is required by complete graph authentication", context do
    result =
      process!(context, payload(context.connection.id), event(context.context, 1, "stored"))

    mutation =
      Repo.with_tenant(context.tenant.id, fn ->
        Repo.get!(CanonicalMutation, result.mutation_id)
      end)

    assert {:ok, _head} =
             StoredIntegrity.current_head(
               context.tenant.id,
               result.document_id,
               ["finance.expense"]
             )

    tampered_read_set =
      put_in(
        mutation.read_set,
        ["hook_execution", "selection_digest"],
        String.duplicate("0", 64)
      )

    refute HookExecutionEvidence.authenticates_stored?(mutation.command, tampered_read_set)

    refute HookExecutionEvidence.authenticates_stored?(
             Map.delete(mutation.command, "hook_execution"),
             Map.delete(mutation.read_set, "hook_execution"),
             mutation.command_codec_version
           )

    assert_raise Postgrex.Error, ~r/Mutation provenance records are immutable/, fn ->
      Repo.with_tenant(context.tenant.id, fn ->
        CanonicalMutation
        |> where([stored], stored.id == ^mutation.id)
        |> Repo.update_all(set: [read_set: tampered_read_set])
      end)
    end
  end

  test "registered codecs derive their authenticated versions from the resource contract" do
    for codec <- ["finance.expense", "finance.invoice"],
        version <- [4, 5, 6] do
      refute HookExecutionEvidence.authenticates_stored?(
               %{"codec" => codec},
               %{},
               version
             )
    end

    for codec <- ["finance.expense", "finance.invoice"],
        version <- [1, 2, 3] do
      assert HookExecutionEvidence.authenticates_stored?(
               %{"codec" => codec},
               %{},
               version
             )
    end
  end

  defp process!(context, payload, mutation_event) do
    assert {:ok, result} =
             ExpenseWorkflow.process(context.tenant, payload,
               mutation_context: context.context,
               mutation_event: mutation_event,
               finalize_mutation_group?: false,
               quarantine?: false
             )

    result
  end

  defp payload(connection_id) do
    %{
      "expense_id" => "hook-expense-#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "amount" => "100.00",
      "currency" => "USD",
      "expense_date" => "2026-07-01",
      "description" => "original",
      "status" => "approved"
    }
  end

  defp event(context, ordinal, key) do
    MutationEventContext.new!(context, group_ordinal: ordinal, event_idempotency_key: key)
  end
end
