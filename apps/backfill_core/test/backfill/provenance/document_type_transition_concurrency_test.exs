# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.DocumentTypeTransitionConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Backfill.Inbound.Finance.VendorBillReactor
  alias Backfill.Provenance.{DocumentTypeTransition, MutationContext}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}
  alias Backfill.TenantsFixtures
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    on_exit(fn -> Sandbox.checkin(Repo) end)
  end

  @tag :production_shaped
  test "two database connections delivering one transition converge on one occurrence" do
    tenant = TenantsFixtures.tenant_fixture()

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "type-transition-race-#{System.unique_integer([:positive])}",
          label: "Document Type Transition Race",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    try do
      assert {:ok, legacy_result} =
               Reactor.run(VendorBillReactor, %{
                 tenant: tenant,
                 payload: %{
                   "bill_id" => "bill-#{System.unique_integer([:positive])}",
                   "connection_id" => connection.id,
                   "vendor_id" => "vendor-#{System.unique_integer([:positive])}",
                   "currency" => "USD",
                   "total_amount" => "100.00",
                   "bill_date" => "2026-07-23"
                 }
               })

      context =
        MutationContext.for_system(tenant.id,
          executor_id: "document-type-transition-concurrency-test",
          executor_version: "v1",
          executor_digest: String.duplicate("c", 64),
          idempotency_scope: "document-type-transition-concurrency",
          idempotency_key: Ecto.UUID.generate()
        )

      assert {:ok, event} =
               DocumentTypeTransition.event_context(
                 context,
                 legacy_result.document_id,
                 "vendor_bill",
                 "same-transition-event"
               )

      results =
        1..2
        |> Enum.map(fn _index ->
          Task.async(fn ->
            :ok = Sandbox.checkout(Repo, sandbox: false)

            try do
              DocumentTypeTransition.transition(
                tenant,
                legacy_result.document_id,
                "vendor_bill",
                context,
                event
              )
            after
              Sandbox.checkin(Repo)
            end
          end)
        end)
        |> Task.await_many(15_000)

      assert [{:ok, first}, {:ok, second}] = results
      assert first.mutation.id == second.mutation.id
      assert first.version.id == second.version.id

      Repo.with_tenant(tenant.id, fn ->
        assert count_for_tenant(CanonicalVersion, tenant.id) == 2
        assert count_for_tenant(CanonicalMutation, tenant.id) == 1
        assert count_for_tenant(LedgerMutationGroup, tenant.id) == 1
      end)
    after
      TenantsFixtures.delete_committed_tenant!(tenant.id)
    end
  end

  defp count_for_tenant(resource, tenant_id) do
    resource
    |> where([record], record.tenant_id == ^tenant_id)
    |> Repo.aggregate(:count, :id)
  end
end
