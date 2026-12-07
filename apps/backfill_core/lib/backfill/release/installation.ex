# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.Installation do
  @moduledoc "Explicit empty-instance initialization and production database checks."

  alias Backfill.Release.Recovery
  alias Ecto.Adapters.SQL

  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}, restart: :temporary}
  end

  def start_link(_opts) do
    verify_schema!(Backfill.Repo)
    verify_role!(Backfill.Repo)
    :ignore
  end

  @doc "Refuses pending or newer migrations before serving requests or running jobs."
  def verify_schema!(repo) do
    expected =
      :backfill_core
      |> Application.app_dir("priv/repo/migrations/*.exs")
      |> Path.wildcard()
      |> Enum.map(fn path ->
        path |> Path.basename() |> String.split("_") |> hd() |> String.to_integer()
      end)
      |> Enum.sort()

    actual = SQL.query!(repo, "SELECT version FROM schema_migrations ORDER BY version", []).rows

    unless actual == Enum.map(expected, &[&1]) do
      raise "Database schema does not match this release. Stop the app, back up, and run the documented migration command."
    end

    :ok
  end

  @doc "Accepts restricted app roles and legacy schema owners with enforced tenant isolation."
  def verify_role!(repo) do
    [[unsafe?, schema_owner?]] =
      SQL.query!(
        repo,
        """
        SELECT r.rolsuper OR r.rolbypassrls OR r.rolcreaterole OR r.rolcreatedb OR (
          n.nspowner <> r.oid AND (
            has_schema_privilege(current_user, 'public', 'CREATE') OR EXISTS (
              SELECT 1 FROM pg_class c
              WHERE c.relnamespace = n.oid AND c.relkind IN ('r', 'p')
                AND pg_has_role(current_user, c.relowner, 'MEMBER')
            )
          )
        ), n.nspowner = r.oid
        FROM pg_roles r CROSS JOIN pg_namespace n
        WHERE r.rolname = current_user AND n.nspname = 'public'
        """,
        []
      ).rows

    if unsafe?,
      do:
        raise(
          "Application database role must be unprivileged or a legacy schema owner without SUPERUSER, BYPASSRLS, CREATEROLE, or CREATEDB."
        )

    if schema_owner? do
      invalid_tables =
        SQL.query!(repo, """
        SELECT c.relname
        FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
          AND (c.relname = 'tenants' OR EXISTS (
            SELECT 1 FROM pg_attribute a
            WHERE a.attrelid = c.oid AND a.attname = 'tenant_id' AND NOT a.attisdropped
          ))
          AND (NOT c.relrowsecurity OR NOT c.relforcerowsecurity OR NOT EXISTS (
            SELECT 1 FROM pg_policy p
            WHERE p.polrelid = c.oid AND p.polname = 'tenant_isolation'
          ))
        ORDER BY c.relname
        """).rows

      unless invalid_tables == [] do
        raise "Legacy schema-owner startup requires ENABLE/FORCE RLS and tenant_isolation on: #{Enum.join(List.flatten(invalid_tables), ", ")}"
      end
    end

    :ok
  end

  @doc "Verifies the migrated database and stored credentials before first startup or a repeated setup."
  def initialize!(repo) do
    verify_schema!(repo)

    {:ok, _counts} =
      repo.transaction(fn ->
        SQL.query!(repo, "SET LOCAL row_security = off", [])
        Recovery.verify_credentials!(repo)
      end)

    :ok
  end
end
