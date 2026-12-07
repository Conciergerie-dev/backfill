# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.MigrationScope do
  @moduledoc "Transactional, owner-only access for cross-tenant data migrations."

  @doc "Restores schema creation for an existing installation's own schema owner."
  def restore_schema_owner_create!(repo) do
    repo.query!("""
    DO $$
    BEGIN
      IF EXISTS (
        SELECT 1 FROM pg_namespace
        WHERE nspname = 'public' AND nspowner = CURRENT_USER::regrole
      ) AND NOT has_schema_privilege(CURRENT_USER, 'public', 'CREATE') THEN
        GRANT CREATE ON SCHEMA public TO CURRENT_USER;
      END IF;
    END $$;
    """)
  end

  @doc """
  Runs maintenance across all rows without requiring SUPERUSER or BYPASSRLS.

  The table owner temporarily authorizes its own role through an additional
  policy. Existing tenant policies and ENABLE/FORCE RLS remain intact. The policy
  is removed before commit; any failure rolls back both the policy and the work.
  """
  def with_owner_access(repo, tables, fun) do
    tables = Enum.map(tables, &("\"" <> String.replace(&1, "\"", "\"\"") <> "\""))

    {:ok, result} =
      repo.transaction(
        fn ->
          [[previous]] = repo.query!("SHOW row_security", []).rows
          repo.query!("SET LOCAL row_security = on", [])

          Enum.each(tables, &grant_owner_access!(repo, &1))

          result = fun.()

          Enum.each(tables, fn table ->
            repo.query!("DROP POLICY backfill_migration_owner ON #{table}", [])
          end)

          repo.query!("SELECT set_config('row_security', $1, true)", [previous])
          result
        end,
        timeout: :infinity
      )

    result
  end

  defp grant_owner_access!(repo, table) do
    # Serialize policy changes and reject additional filters that could
    # silently make an all-tenant backfill incomplete.
    repo.query!("LOCK TABLE #{table} IN ACCESS EXCLUSIVE MODE", [], timeout: :infinity)

    [[restricted?]] =
      repo.query!(
        "SELECT EXISTS (SELECT 1 FROM pg_policy WHERE polrelid = $1::text::regclass AND NOT polpermissive)",
        [table]
      ).rows

    if restricted?, do: raise("Restrictive RLS policy prevents complete migration of #{table}")

    repo.query!(
      "CREATE POLICY backfill_migration_owner ON #{table} TO CURRENT_USER USING (true) WITH CHECK (true)",
      []
    )
  end
end
