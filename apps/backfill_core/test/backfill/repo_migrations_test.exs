# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.RepoMigrationsTest do
  use Backfill.DataCase, async: true

  @migrations_dir Path.expand("../../priv/repo/migrations", __DIR__)

  test "direct migration rejects an existing history before provisioning" do
    Code.require_file(Path.join(@migrations_dir, "20261204010000_baseline_database.exs"))
    before = Repo.query!("SELECT * FROM public.schema_migrations ORDER BY version").rows

    assert_raise RuntimeError, ~r/The public baseline requires an empty migration history/, fn ->
      Ecto.Migrator.up(Repo, 99_990_101_000_000, Backfill.Repo.Migrations.BaselineDatabase,
        skip_table_creation: true,
        migration_lock: false,
        log: false
      )
    end

    assert Repo.query!("SELECT * FROM public.schema_migrations ORDER BY version").rows == before
  end

  test "release maintenance rejects unknown migration versions" do
    Repo.query!("INSERT INTO public.schema_migrations (version) VALUES (99990101000000)")
    assert_raise RuntimeError, ~r/Refusing to migrate or start/, &Backfill.Release.migrate/0
  end

  test "migration versions are unique" do
    duplicates =
      @migrations_dir
      |> Path.join("*.exs")
      |> Path.wildcard()
      |> Enum.group_by(fn path ->
        path
        |> Path.basename()
        |> String.slice(0, 14)
      end)
      |> Enum.filter(fn {_version, files} -> length(files) > 1 end)
      |> Enum.map(fn {version, files} ->
        {version, Enum.map(files, &Path.basename/1)}
      end)
      |> Enum.sort()

    assert duplicates == []
  end

  test "every tenant table enforces a tenant isolation policy" do
    assert Repo.query!("""
           SELECT c.relname FROM pg_class c
           WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p')
             AND (c.relname = 'tenants' OR EXISTS (
               SELECT FROM pg_attribute a
               WHERE a.attrelid = c.oid AND a.attname = 'tenant_id' AND NOT a.attisdropped
             ))
             AND (NOT c.relrowsecurity OR NOT c.relforcerowsecurity OR NOT EXISTS (
               SELECT FROM pg_policy p WHERE p.polrelid = c.oid AND p.polname = 'tenant_isolation'
             ))
           """).rows == []
  end

  test "bank mutation attempts retain authority, foreign keys and deletion protection" do
    definitions =
      Repo.query!("""
      SELECT pg_get_constraintdef(oid) FROM pg_constraint
      WHERE conrelid = 'public.bank_transaction_mutation_attempts'::regclass
      """).rows
      |> List.flatten()
      |> Enum.join("\n")

    assert definitions =~ "FOREIGN KEY (tenant_id, bank_transaction_id)"
    assert definitions =~ "FOREIGN KEY (tenant_id, target_document_id, target_version_id)"
    assert definitions =~ "jsonb_typeof(authority) = 'object'"

    assert [[true]] =
             Repo.query!("""
             SELECT EXISTS (
               SELECT FROM pg_trigger
               WHERE tgrelid = 'public.bank_transaction_mutation_attempts'::regclass
                 AND tgfoid = 'public.prevent_delete_unless_cascade()'::regprocedure
                 AND tgname = 'prevent_bank_transaction_mutation_attempt_delete'
                 AND tgenabled IN ('O', 'A')
             )
             """).rows
  end
end
