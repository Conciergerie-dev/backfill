# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.StartupTest do
  use Backfill.DataCase, async: false

  alias Backfill.Release.Startup
  alias Backfill.Test.MaintenanceRepo

  test "current schema starts repeatedly under the unprivileged application role" do
    Repo.query!("SET LOCAL ROLE backfill_app", [])
    assert :ok = Startup.migrate!(Repo)
    assert :ok = Startup.migrate!(Repo)
  end

  @tag maintenance_sandbox: :owner
  @tag :creates_roles
  test "pending table migrations do not require schema creation when migration history exists" do
    directory =
      Path.join(System.tmp_dir!(), "backfill-startup-#{System.unique_integer([:positive])}")

    File.mkdir!(directory)
    on_exit(fn -> File.rm_rf!(directory) end)

    File.write!(Path.join(directory, "99990101000000_startup_permission_fixture.exs"), """
    defmodule Backfill.Repo.Migrations.StartupPermissionFixture do
      use Ecto.Migration

      # Disable locking only for this fixture: the SQL sandbox shares one connection.
      @disable_migration_lock true

      def change do
        alter table(:startup_permission_fixture) do
          add :migrated, :boolean, default: true
        end

        execute("UPDATE startup_permission_fixture SET value = value + 1")
      end
    end
    """)

    for statement <- [
          "CREATE ROLE backfill_startup_test_owner NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE",
          "GRANT USAGE ON SCHEMA public TO backfill_startup_test_owner",
          "REVOKE CREATE ON SCHEMA public FROM PUBLIC",
          "CREATE TABLE startup_permission_fixture (value integer NOT NULL)",
          "INSERT INTO startup_permission_fixture VALUES (0)",
          "ALTER TABLE startup_permission_fixture OWNER TO backfill_startup_test_owner",
          "GRANT SELECT, INSERT, DELETE ON schema_migrations TO backfill_startup_test_owner",
          "SET LOCAL ROLE backfill_startup_test_owner"
        ] do
      Repo.query!(statement, [])
    end

    assert Repo.query!("SELECT has_schema_privilege(current_user, 'public', 'CREATE')", []).rows ==
             [[false]]

    paths = [Ecto.Migrator.migrations_path(Repo), directory]
    assert :ok = Startup.migrate!(MaintenanceRepo, paths)
    assert :ok = Startup.migrate!(MaintenanceRepo, paths)

    assert Repo.query!("SELECT value, migrated FROM startup_permission_fixture", []).rows ==
             [[1, true]]

    assert Repo.query!(
             "SELECT version FROM schema_migrations WHERE version = 99990101000000",
             []
           ).rows ==
             [[99_990_101_000_000]]

    assert Repo.query!("SELECT has_schema_privilege(current_user, 'public', 'CREATE')", []).rows ==
             [[false]]
  end

  test "unknown migrations prevent startup before any pending migration is applied" do
    Repo.query!(
      "INSERT INTO schema_migrations (version, inserted_at) VALUES (99999999999999, now())",
      []
    )

    Repo.query!(
      "DELETE FROM schema_migrations WHERE version = (SELECT min(version) FROM schema_migrations)",
      []
    )

    before = Repo.query!("SELECT version FROM schema_migrations ORDER BY version", []).rows

    assert_raise RuntimeError, ~r/Refusing to migrate or start/, fn -> Startup.migrate!(Repo) end

    assert Repo.query!("SELECT version FROM schema_migrations ORDER BY version", []).rows ==
             before
  end

  @tag maintenance_sandbox: :owner
  test "pending migrations restore schema creation for the legacy schema owner" do
    directory =
      Path.join(System.tmp_dir!(), "backfill-owner-startup-#{System.unique_integer([:positive])}")

    File.mkdir!(directory)
    on_exit(fn -> File.rm_rf!(directory) end)

    File.write!(Path.join(directory, "99990102000000_startup_owner_fixture.exs"), """
    defmodule Backfill.Repo.Migrations.StartupOwnerFixture do
      use Ecto.Migration

      # Disable locking only for this fixture: the SQL sandbox shares one connection.
      @disable_migration_lock true

      def up do
        execute("CREATE FUNCTION startup_owner_before() RETURNS integer LANGUAGE sql AS 'SELECT 1'")
      end
    end
    """)

    for statement <- [
          "ALTER SCHEMA public OWNER TO backfill_app",
          "REVOKE CREATE ON SCHEMA public FROM backfill_app, PUBLIC",
          "GRANT SELECT, INSERT, DELETE ON schema_migrations TO backfill_app",
          "SET LOCAL ROLE backfill_app"
        ] do
      Repo.query!(statement, [])
    end

    assert Repo.query!("SELECT has_schema_privilege(current_user, 'public', 'CREATE')", []).rows ==
             [[false]]

    paths = [Ecto.Migrator.migrations_path(Repo), directory]
    assert :ok = Startup.migrate!(MaintenanceRepo, paths)
    assert :ok = Startup.migrate!(MaintenanceRepo, paths)

    assert Repo.query!("SELECT startup_owner_before()", []).rows ==
             [[1]]
  end
end
