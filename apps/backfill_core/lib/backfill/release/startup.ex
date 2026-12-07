# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.Startup do
  @moduledoc "Container startup migrations, before application supervision begins."

  alias Backfill.Repo.MigrationScope
  alias Ecto.Adapters.SQL

  @doc "Migrates forward; an up-to-date database needs only read access."
  def migrate!(repo), do: migrate!(repo, Ecto.Migrator.migrations_path(repo))

  def migrate!(repo, path) do
    [[table]] = SQL.query!(repo, "SELECT to_regclass('public.schema_migrations')", []).rows

    migrations =
      if table do
        Ecto.Migrator.migrations(repo, path, skip_table_creation: true, migration_lock: false)
      else
        []
      end

    if Enum.any?(migrations, fn {_, _, name} -> name == "** FILE NOT FOUND **" end) do
      raise "Database contains migrations absent from this image. Refusing to migrate or start; use the matching image or restore a coordinated backup."
    end

    if is_nil(table) or Enum.any?(migrations, fn {status, _, _} -> status == :down end) do
      IO.puts("Applying pending database migrations before starting Backfill...")
      MigrationScope.restore_schema_owner_create!(repo)
      Ecto.Migrator.run(repo, path, :up, all: true, skip_table_creation: not is_nil(table))
    end

    :ok
  end
end
