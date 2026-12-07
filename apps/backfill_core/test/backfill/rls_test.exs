# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.RLSTest do
  @moduledoc """
  Tests that Postgres row-level security policies enforce tenant isolation.

  Fixtures are created as the superuser (postgres). Then `with_rls_role/1`
  switches to the non-superuser `backfill_app` role, and queries verify that
  RLS policies block cross-tenant access and allow same-tenant access.
  """
  use Backfill.DataCase, async: false

  alias Backfill.Repo

  @rls_policy_tables ~w(
    tenants
    tenant_users
    tenant_features
    notifications
    extension_versions
    finance_adjustments
    finance_capital_transactions
    finance_contributions
    finance_dimension_definitions
    finance_dimension_values
    finance_disputes
    finance_payout_reversals
    finance_reserve_transactions
    finance_stripe_fees
    finance_topups
  )

  setup do
    ensure_role!()

    tenant_a = insert_tenant!("Acme Corp")
    tenant_b = insert_tenant!("Globex LLC")
    invoice_a = insert_invoice!(tenant_a.id, "acme-inv-001")

    Repo.clear_tenant()

    on_exit(fn ->
      Repo.clear_tenant()
      Repo.query("RESET ROLE", [])
    end)

    {:ok, tenant_a: tenant_a, tenant_b: tenant_b, invoice_a: invoice_a}
  end

  describe "read isolation" do
    test "correct tenant context returns matching rows", ctx do
      with_rls_role(fn ->
        Repo.put_tenant(to_string(ctx.tenant_a.id))

        {:ok, result} =
          Repo.query(
            "SELECT id FROM finance_invoices WHERE id = $1",
            [Ecto.UUID.dump!(ctx.invoice_a.id)]
          )

        assert length(result.rows) == 1
      end)
    end

    test "wrong tenant context returns no rows", ctx do
      with_rls_role(fn ->
        Repo.put_tenant(to_string(ctx.tenant_b.id))

        {:ok, result} =
          Repo.query(
            "SELECT id FROM finance_invoices WHERE id = $1",
            [Ecto.UUID.dump!(ctx.invoice_a.id)]
          )

        assert result.rows == []
      end)
    end

    test "no tenant context returns no rows", ctx do
      with_rls_role(fn ->
        Repo.clear_tenant()

        {:ok, result} =
          Repo.query(
            "SELECT id FROM finance_invoices WHERE id = $1",
            [Ecto.UUID.dump!(ctx.invoice_a.id)]
          )

        assert result.rows == []
      end)
    end
  end

  describe "write isolation" do
    test "INSERT blocked without matching tenant context", ctx do
      with_rls_role(fn ->
        Repo.put_tenant(to_string(ctx.tenant_b.id))

        result =
          Repo.query(
            """
            INSERT INTO finance_invoices (
              id, tenant_id, source_system, source_id, document_type,
              document_number, currency, total_amount, recorded_at,
              inserted_at, updated_at
            ) VALUES (
              gen_random_uuid(), $1, 'test', 'rls-blocked', 'finance.invoice',
              'INV-BLOCKED', 'USD', 100.00, NOW(), NOW(), NOW()
            )
            """,
            [Ecto.UUID.dump!(ctx.tenant_a.id)]
          )

        assert {:error, %Postgrex.Error{postgres: %{code: :insufficient_privilege}}} = result
      end)
    end

    test "UPDATE for wrong tenant affects zero rows", ctx do
      with_rls_role(fn ->
        Repo.put_tenant(to_string(ctx.tenant_b.id))

        {:ok, result} =
          Repo.query(
            "UPDATE finance_invoices SET document_number = 'HACKED' WHERE id = $1",
            [Ecto.UUID.dump!(ctx.invoice_a.id)]
          )

        assert result.num_rows == 0
      end)
    end

    test "DELETE for wrong tenant affects zero rows", ctx do
      with_rls_role(fn ->
        Repo.put_tenant(to_string(ctx.tenant_b.id))

        {:ok, result} =
          Repo.query(
            "DELETE FROM finance_invoices WHERE id = $1",
            [Ecto.UUID.dump!(ctx.invoice_a.id)]
          )

        assert result.num_rows == 0
      end)
    end
  end

  describe "tenant table isolation" do
    test "owner role cannot bypass tenant isolation with FORCE RLS", ctx do
      with_rls_role(fn ->
        Repo.put_tenant(to_string(ctx.tenant_a.id))

        {:ok, result} =
          Repo.query("SELECT id FROM tenants WHERE id = $1", [
            Ecto.UUID.dump!(ctx.tenant_b.id)
          ])

        assert result.rows == []
      end)
    end

    test "cross-tenant lookup policy allows explicit pre-auth SELECTs", ctx do
      with_rls_role(fn ->
        Repo.clear_tenant()

        {:ok, result} =
          Repo.transaction(fn ->
            Repo.query!("SELECT set_config('app.cross_tenant_lookup', 'true', true)", [])

            Repo.query!("SELECT id FROM tenants WHERE id = $1", [
              Ecto.UUID.dump!(ctx.tenant_b.id)
            ])
          end)

        assert length(result.rows) == 1
      end)
    end
  end

  describe "policy state" do
    test "remediated tenant-scoped tables force RLS and expose tenant_isolation policy" do
      rls_rows =
        Repo.query!(
          """
          SELECT relname, relrowsecurity, relforcerowsecurity
          FROM pg_class
          WHERE relname = ANY($1)
          """,
          [@rls_policy_tables]
        ).rows
        |> Map.new(fn [table, enabled?, forced?] -> {table, {enabled?, forced?}} end)

      policy_rows =
        Repo.query!(
          """
          SELECT tablename
          FROM pg_policies
          WHERE tablename = ANY($1) AND policyname = 'tenant_isolation'
          """,
          [@rls_policy_tables]
        ).rows
        |> MapSet.new(fn [table] -> table end)

      for table <- @rls_policy_tables do
        assert Map.fetch!(rls_rows, table) == {true, true}
        assert MapSet.member?(policy_rows, table)
      end
    end
  end

  # -- Helpers ----------------------------------------------------------------

  defp insert_tenant!(name) do
    tenant_id = Ecto.UUID.generate()

    slug =
      "#{String.downcase(String.replace(name, ~r/[^a-zA-Z]/, ""))}-#{System.unique_integer([:positive])}"

    Repo.put_tenant(tenant_id)

    Backfill.Resources.Tenant
    |> Ash.Changeset.for_create(:create, %{id: tenant_id, name: name, slug: slug})
    |> Ash.create!(tenant: tenant_id)
  end

  defp insert_invoice!(tenant_id, source_id) do
    Repo.put_tenant(to_string(tenant_id))

    Backfill.Resources.Finance.Invoice
    |> Ash.Changeset.for_create(:create, %{
      tenant_id: tenant_id,
      source_system: "seed",
      source_id: source_id,
      document_type: "finance.invoice",
      document_number: String.upcase(source_id),
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      recorded_at: DateTime.utc_now() |> DateTime.truncate(:second)
    })
    |> Ash.create!(tenant: tenant_id)
  end

  defp ensure_role! do
    Repo.query!(
      """
      DO $$
      BEGIN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'backfill_app') THEN
          CREATE ROLE backfill_app;
        END IF;
      END
      $$;
      """,
      []
    )
  rescue
    _ -> :ok
  end
end
