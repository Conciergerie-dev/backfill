# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Migrations.MaintenanceScopeTest do
  use Backfill.DataCase, async: false

  alias Backfill.Test.MaintenanceRepo, as: Repo

  @moduletag maintenance_sandbox: :owner
  @moduletag :creates_roles

  alias Backfill.Repo.MigrationScope

  @table "backfill_migration_scope_records"
  @owner "backfill_migration_scope_owner"
  @tenant "10000000-0000-0000-0000-000000000001"
  @other_tenant "10000000-0000-0000-0000-000000000002"

  setup do
    Repo.query!("CREATE ROLE #{@owner} NOLOGIN NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE")

    Repo.query!("""
    CREATE TABLE #{@table} (
      id integer PRIMARY KEY,
      tenant_id uuid NOT NULL,
      migrated boolean NOT NULL DEFAULT false
    )
    """)

    Repo.query!("ALTER TABLE #{@table} OWNER TO #{@owner}")
    Repo.query!("ALTER TABLE #{@table} ENABLE ROW LEVEL SECURITY")
    Repo.query!("ALTER TABLE #{@table} FORCE ROW LEVEL SECURITY")

    Repo.query!("""
    CREATE POLICY tenant_isolation ON #{@table}
      USING (tenant_id::text = current_setting('app.current_tenant', true))
      WITH CHECK (tenant_id::text = current_setting('app.current_tenant', true))
    """)

    Repo.query!("GRANT SELECT, INSERT, UPDATE, DELETE ON #{@table} TO backfill_app")

    Repo.query!(
      "INSERT INTO #{@table} (id, tenant_id) VALUES (1, $1::text::uuid), (2, $2::text::uuid)",
      [@tenant, @other_tenant]
    )

    Repo.query!("SELECT set_config('app.current_tenant', '', true)")
    Repo.query!("SET LOCAL ROLE #{@owner}")
    :ok
  end

  test "managed owner updates every tenant while RLS remains enabled and forced" do
    assert Repo.query!("SELECT rolsuper, rolbypassrls FROM pg_roles WHERE rolname = current_user").rows ==
             [[false, false]]

    Repo.query!("SET LOCAL row_security = off")

    assert :migrated =
             MigrationScope.with_owner_access(Repo, [@table], fn ->
               assert Repo.query!("SHOW row_security").rows == [["on"]]
               assert_rls_enabled()
               assert Repo.query!("UPDATE #{@table} SET migrated = true").num_rows == 2
               :migrated
             end)

    assert Repo.query!("SHOW row_security").rows == [["off"]]
    assert_only_tenant_policy()
    assert_rls_enabled()

    Repo.query!("RESET ROLE")

    assert Repo.query!("SELECT id, migrated FROM #{@table} ORDER BY id").rows ==
             [[1, true], [2, true]]
  end

  test "successful maintenance preserves a caller's enabled row security" do
    Repo.query!("SET LOCAL row_security = on")

    assert 2 =
             MigrationScope.with_owner_access(Repo, [@table], fn ->
               Repo.query!("SELECT id FROM #{@table}").num_rows
             end)

    assert Repo.query!("SHOW row_security").rows == [["on"]]
    assert Repo.query!("SELECT id FROM #{@table}").rows == []
    assert_only_tenant_policy()
  end

  test "the application role stays tenant isolated even while the owner policy exists" do
    MigrationScope.with_owner_access(Repo, [@table], fn ->
      Repo.query!("SET LOCAL ROLE backfill_app")
      Repo.query!("SELECT set_config('app.current_tenant', $1, true)", [@tenant])

      assert Repo.query!("SELECT id FROM #{@table}").rows == [[1]]
      assert Repo.query!("UPDATE #{@table} SET migrated = true WHERE id = 2").num_rows == 0

      Repo.query!("SET LOCAL ROLE #{@owner}")
      assert Repo.query!("SELECT id FROM #{@table} ORDER BY id").rows == [[1], [2]]
    end)

    assert_only_tenant_policy()
  end

  test "the application role cannot grant itself maintenance access" do
    Repo.query!("SET LOCAL ROLE backfill_app")
    Repo.query!("SELECT set_config('app.current_tenant', $1, true)", [@tenant])

    error =
      assert_raise Postgrex.Error, fn ->
        MigrationScope.with_owner_access(Repo, [@table], fn ->
          flunk("an application role must not enter the maintenance callback")
        end)
      end

    assert error.postgres.code == :insufficient_privilege
    assert Repo.query!("SELECT id FROM #{@table}").rows == [[1]]
    assert_only_tenant_policy()
    assert_rls_enabled()
  end

  test "a failed callback rolls back writes, temporary access and the row security setting" do
    Repo.query!("SET LOCAL row_security = off")

    assert_raise RuntimeError, "migration failed", fn ->
      MigrationScope.with_owner_access(Repo, [@table], fn ->
        assert Repo.query!("UPDATE #{@table} SET migrated = true").num_rows == 2
        raise "migration failed"
      end)
    end

    assert Repo.query!("SHOW row_security").rows == [["off"]]
    assert_only_tenant_policy()
    assert_rls_enabled()

    Repo.query!("RESET ROLE")

    assert Repo.query!("SELECT id, migrated FROM #{@table} ORDER BY id").rows ==
             [[1, false], [2, false]]
  end

  test "restrictive policies fail before maintenance can silently skip rows" do
    Repo.query!("CREATE POLICY restrict_maintenance ON #{@table} AS RESTRICTIVE USING (false)")
    Repo.query!("SET LOCAL row_security = off")

    assert_raise RuntimeError, ~r/restrictive/i, fn ->
      MigrationScope.with_owner_access(Repo, [@table], fn ->
        flunk("a restrictive policy must prevent the maintenance callback")
      end)
    end

    assert Repo.query!("SHOW row_security").rows == [["off"]]

    assert Repo.query!(
             "SELECT policyname FROM pg_policies WHERE schemaname = 'public' AND tablename = $1 ORDER BY policyname",
             [@table]
           ).rows == [["restrict_maintenance"], ["tenant_isolation"]]

    assert_rls_enabled()
  end

  test "a database error preserves its cause and rolls back writes and temporary access" do
    Repo.query!("SET LOCAL row_security = off")

    error =
      assert_raise Postgrex.Error, fn ->
        MigrationScope.with_owner_access(Repo, [@table], fn ->
          assert Repo.query!("UPDATE #{@table} SET migrated = true").num_rows == 2
          Repo.query!("SELECT 1 / 0")
        end)
      end

    assert error.postgres.code == :division_by_zero
    assert Repo.query!("SHOW row_security").rows == [["off"]]
    assert_only_tenant_policy()
    assert_rls_enabled()

    Repo.query!("RESET ROLE")

    assert Repo.query!("SELECT id, migrated FROM #{@table} ORDER BY id").rows ==
             [[1, false], [2, false]]
  end

  defp assert_only_tenant_policy do
    assert Repo.query!(
             "SELECT policyname FROM pg_policies WHERE schemaname = 'public' AND tablename = $1",
             [@table]
           ).rows == [["tenant_isolation"]]
  end

  defp assert_rls_enabled do
    assert Repo.query!(
             "SELECT relrowsecurity, relforcerowsecurity FROM pg_class WHERE oid = $1::text::regclass",
             [@table]
           ).rows == [[true, true]]
  end
end
