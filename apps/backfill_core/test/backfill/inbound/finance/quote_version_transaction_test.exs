# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.QuoteVersionTransactionTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Backfill.{Actor, DataCase, Repo}
  alias Backfill.Domains.{Document, Procurement}
  alias Backfill.Inbound.Finance.QuoteWorkflow
  alias Backfill.TenantsFixtures
  alias Ecto.Adapters.SQL.Sandbox

  test "a rejected correction version rolls back the quote update and a retry commits both" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    tenant = TenantsFixtures.tenant_fixture()

    actor =
      Actor.for_api_client(tenant,
        api_client_id: Ecto.UUID.generate(),
        api_client_name: "Quote API",
        scopes: ["finance:write", "finance:read"]
      )

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.with_tenant(tenant.id, fn ->
          Repo.query!("DELETE FROM oban_jobs WHERE args->>'tenant_id' = $1", [tenant.id])
          Repo.query!("DELETE FROM tenants WHERE id = $1", [Ecto.UUID.dump!(tenant.id)])
        end)
      end)
    end)

    DataCase.with_rls_role(fn ->
      assert Repo.query!(
               "SELECT rolsuper, rolbypassrls FROM pg_roles WHERE rolname = current_user"
             ).rows ==
               [[false, false]]

      assert_correction_and_retry(tenant, actor)
    end)
  end

  defp assert_correction_and_retry(tenant, actor) do
    opts = [actor: actor, tenant: tenant.id]

    {:ok, quote} =
      QuoteWorkflow.create(
        tenant,
        %{
          source_id: Ecto.UUID.generate(),
          source_system: "manual",
          description: "Original",
          issued_at: ~U[2026-07-01 00:00:00Z],
          currency: "USD",
          total_amount: "12.50"
        },
        opts
      )

    # The quote action accepts clearing issued_at. Canonical version creation
    # requires a source accounting date, after the quote has been updated.
    assert {:error, error} =
             QuoteWorkflow.update(quote, %{description: "Updated", issued_at: nil}, opts)

    assert Exception.message(error) =~ "source accounting date"

    audit =
      from(job in Oban.Job,
        where: fragment("?->>'resource_id' = ?", job.args, ^quote.id),
        where: fragment("?->>'action' = 'quote.update'", job.args),
        select: job.args
      )

    assert Repo.all(audit) == []
    assert Procurement.get_canonical_quote!(quote.id, opts).description == "Original"
    assert Document.list_document_versions!(quote.id, opts) == []

    assert {:ok, %{description: "Updated"}} =
             QuoteWorkflow.update(quote, %{description: "Updated"}, opts)

    assert [%{"actor_type" => "api_client", "actor_id" => actor_id}] = Repo.all(audit)
    assert actor_id == actor.api_client_id
    assert [_version] = Document.list_document_versions!(quote.id, opts)

    # Ash skips its begin callback when reusing an enclosing transaction.
    outer_tenant = Ecto.UUID.generate()

    Repo.with_tenant(outer_tenant, fn ->
      assert {:ok, %{description: "Nested"}} =
               QuoteWorkflow.update(quote, %{description: "Nested"}, opts)

      assert Repo.current_tenant_id() == outer_tenant
    end)
  end
end
