# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.BaselineDatabase do
  use Ecto.Migration

  alias Backfill.Repo.MigrationScope

  def up do
    # Ecto also exposes a direct Mix migration path outside the release startup guard.
    # Reject a legacy history before creating objects or changing the cluster-wide login.
    if repo().query!("SELECT version FROM public.schema_migrations LIMIT 1").rows != [] do
      raise "The public baseline requires an empty migration history. Restore the matching release and database backup."
    end

    execute("CREATE EXTENSION IF NOT EXISTS citext WITH SCHEMA public")
    execute("CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA public")

    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'backfill_app') THEN
        CREATE ROLE backfill_app NOLOGIN;
      END IF;
      IF NOT pg_has_role(CURRENT_USER, 'backfill_app', 'MEMBER') THEN
        GRANT backfill_app TO CURRENT_USER;
      END IF;
    END
    $$;
    """)

    password = Backfill.Release.DatabaseRolePassword.fetch!()

    execute(fn -> maybe_set_app_role_password(password) end)

    execute("""
    DO $$
    DECLARE
      db text := current_database();
    BEGIN
      EXECUTE format('GRANT CONNECT, TEMP ON DATABASE %I TO backfill_app', db);
    END
    $$;
    """)

    execute("REVOKE CREATE ON SCHEMA public FROM backfill_app, PUBLIC")
    execute(fn -> MigrationScope.restore_schema_owner_create!(repo()) end)
    execute("GRANT USAGE ON SCHEMA public TO backfill_app")
    execute("GRANT SELECT, INSERT, UPDATE, DELETE ON public.schema_migrations TO backfill_app")

    execute("""
    ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO backfill_app
    """)

    execute("""
    ALTER DEFAULT PRIVILEGES IN SCHEMA public
    GRANT USAGE, SELECT ON SEQUENCES TO backfill_app
    """)
  end

  # Jarvis's Mark sandbox provisions backfill_app ahead of time and gives its
  # database role no right to alter other roles; test databases never log in as it there.
  defp maybe_set_app_role_password(password) do
    if Application.fetch_env!(:backfill_core, :environment) == :test and
         not can_alter_roles?() do
      :ok
    else
      set_app_role_password(password)
    end
  end

  defp can_alter_roles? do
    %{rows: [[allowed]]} =
      repo().query!(
        "SELECT rolsuper OR rolcreaterole FROM pg_roles WHERE rolname = CURRENT_USER",
        [],
        log: false
      )

    allowed
  end

  defp set_app_role_password(password) do
    repo().query!(
      "SELECT set_config('backfill.app_database_role_password', $1, true)",
      [password],
      log: false
    )

    repo().query!(
      """
      DO $$
      DECLARE
        password text := current_setting('backfill.app_database_role_password', true);
      BEGIN
        IF password IS NULL OR password = '' THEN
          RAISE EXCEPTION 'backfill application database role password is missing';
        END IF;

        EXECUTE format('ALTER ROLE backfill_app WITH LOGIN PASSWORD %L', password);
      END
      $$;
      """,
      [],
      log: false
    )
  end

end
