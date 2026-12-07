# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.MigrationRehearsal do
  @moduledoc "Fresh-install and merge-base upgrade migration rehearsal orchestrator."

  alias Backfill.Testing.{Environment, EvidenceWriter, MigrationRules, MigrationSnapshot, Paths}

  @migration_path "apps/backfill_core/priv/repo/migrations"

  @spec run(keyword()) :: {:ok, map()} | {:error, map()}
  def run(opts \\ []) do
    Environment.ensure_allowed!()

    root = Paths.project_root()
    base_ref = Keyword.get(opts, :base, "origin/main")
    evidence_dir = Keyword.get(opts, :evidence_dir, Path.join(root, "tmp/migration-rehearsal"))

    base_sha = String.trim(git!(root, ["merge-base", base_ref, "HEAD"]))
    changed_paths = changed_migrations(root, base_sha)

    if changed_paths == [] do
      result = %{
        "schema_version" => 1,
        "status" => "skipped",
        "base_ref" => base_ref,
        "base_sha" => base_sha,
        "changed_migrations" => [],
        "message" => "no changed migrations"
      }

      write_result(result, evidence_dir)
      {:ok, result}
    else
      execute_rehearsal(root, base_ref, base_sha, changed_paths, evidence_dir, opts)
    end
  end

  defp execute_rehearsal(root, base_ref, base_sha, changed_paths, evidence_dir, opts) do
    run_suffix = :crypto.strong_rand_bytes(6) |> Base.encode16(case: :lower)
    upgrade_db = "backfill_rehearsal_upgrade_#{run_suffix}"
    fresh_db = "backfill_rehearsal_fresh_#{run_suffix}"
    started_at = DateTime.utc_now()
    started_mono = System.monotonic_time(:millisecond)

    try do
      static_findings = MigrationRules.check(changed_paths)
      base_migration_dir = extract_base_migrations(root, base_sha, run_suffix)

      {cache_status, base_duration_ms} =
        prepare_base_database(root, upgrade_db, base_migration_dir, base_sha)

      tenant_columns =
        query_json(
          upgrade_db,
          """
          SELECT json_agg(column_name ORDER BY ordinal_position)::text
          FROM information_schema.columns
          WHERE table_schema = 'public' AND table_name = 'tenants'
          """,
          root
        )

      fixture = fixture_paths(root, tenant_columns)

      command!(
        "psql",
        psql_args(upgrade_db) ++ ["-v", "ON_ERROR_STOP=1", "-f", fixture.sql],
        root
      )

      pre = capture_snapshot(upgrade_db, root)
      sizes_before = capture_table_sizes(upgrade_db, root)

      fresh_started = System.monotonic_time(:millisecond)
      create_database!(fresh_db, root)
      migrate!(root, fresh_db, Path.join(root, @migration_path))
      fresh_duration_ms = System.monotonic_time(:millisecond) - fresh_started
      fresh_rls = capture_rls(fresh_db, root)

      upgrade_started = System.monotonic_time(:millisecond)

      migrate!(root, upgrade_db, Path.join(root, @migration_path))
      upgrade_duration_ms = System.monotonic_time(:millisecond) - upgrade_started

      post = capture_snapshot(upgrade_db, root)
      sizes_after = capture_table_sizes(upgrade_db, root)
      semantic = MigrationSnapshot.validate(pre, post)
      locks = capture_locks(upgrade_db, root)

      passed? =
        not MigrationRules.failed?(static_findings) and semantic["passed"] and
          fresh_rls["invalid_tenant_tables"] == []

      result = %{
        "schema_version" => 1,
        "status" => if(passed?, do: "passed", else: "failed"),
        "started_at" => DateTime.to_iso8601(started_at),
        "finished_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "base_ref" => base_ref,
        "base_sha" => base_sha,
        "head_sha" => git!(root, ["rev-parse", "HEAD"]) |> String.trim(),
        "changed_migrations" => Enum.map(changed_paths, &Path.relative_to(&1, root)),
        "fixture" => %{
          "id" => fixture.id,
          "manifest" => fixture.manifest,
          "checksum" => sha256_file(fixture.sql)
        },
        "static_findings" => Enum.map(static_findings, &stringify_finding/1),
        "upgrade" => %{
          "path" => "forward_migration",
          "base_cache" => cache_status,
          "base_prepare_duration_ms" => base_duration_ms,
          "migration_duration_ms" => upgrade_duration_ms,
          "semantic" => semantic,
          "table_sizes_before" => sizes_before,
          "table_sizes_after" => sizes_after,
          "remaining_locks" => locks
        },
        "fresh_install" => %{
          "duration_ms" => fresh_duration_ms,
          "rls" => fresh_rls
        },
        "total_duration_ms" => System.monotonic_time(:millisecond) - started_mono
      }

      write_result(result, evidence_dir)

      if passed?, do: {:ok, result}, else: {:error, result}
    rescue
      error ->
        result = %{
          "schema_version" => 1,
          "status" => "error",
          "base_ref" => base_ref,
          "base_sha" => base_sha,
          "changed_migrations" => Enum.map(changed_paths, &Path.relative_to(&1, root)),
          "message" => Exception.message(error),
          "finished_at" => DateTime.utc_now() |> DateTime.to_iso8601()
        }

        write_result(result, evidence_dir)
        {:error, result}
    after
      unless Keyword.get(opts, :keep_databases, false) do
        drop_database(upgrade_db, root)
        drop_database(fresh_db, root)
      end
    end
  end

  defp changed_migrations(root, base_sha) do
    root
    |> git!(["diff", "--name-only", base_sha, "--", @migration_path])
    |> String.split("\n", trim: true)
    |> Enum.map(&Path.join(root, &1))
    |> Enum.filter(fn path ->
      relative_path = Path.relative_to(path, root)

      File.regular?(path) and
        case System.cmd("git", ["show", "#{base_sha}:#{relative_path}"],
               cd: root,
               stderr_to_stdout: true
             ) do
          {base_contents, 0} -> MigrationRules.changed?(base_contents, File.read!(path))
          {_output, _status} -> true
        end
    end)
  end

  defp extract_base_migrations(root, base_sha, suffix) do
    target = Path.join([root, "tmp", "migration-rehearsal", "base-migrations-#{suffix}"])
    File.mkdir_p!(target)

    root
    |> git!(["ls-tree", "-r", "--name-only", base_sha, "--", @migration_path])
    |> String.split("\n", trim: true)
    |> Enum.each(fn path ->
      contents = git!(root, ["show", "#{base_sha}:#{path}"])
      destination = Path.join(target, Path.relative_to(path, @migration_path))
      File.mkdir_p!(Path.dirname(destination))
      File.write!(destination, contents)
    end)

    target
  end

  defp prepare_base_database(root, database, migrations, base_sha) do
    cache = base_cache_path(root, base_sha, migrations)
    started = System.monotonic_time(:millisecond)
    create_database!(database, root)

    status =
      if File.regular?(cache) do
        restore_cache!(cache, database, root)
        "hit"
      else
        migrate!(root, database, migrations)
        File.mkdir_p!(Path.dirname(cache))

        command!(
          "pg_dump",
          postgres_args() ++ ["--format=custom", "--file", cache, database],
          root
        )

        "miss"
      end

    {status, System.monotonic_time(:millisecond) - started}
  end

  defp restore_cache!(cache, database, root) do
    restore_path = Path.join([root, "tmp", "migration-rehearsal", "restore-#{database}.sql"])

    command!(
      "pg_restore",
      postgres_args() ++ ["--no-owner", "--file", restore_path, cache],
      root
    )

    # A newer pg_dump client can emit settings that an older rehearsal server
    # does not recognize. They do not affect schema or data semantics, so keep
    # the cache portable by removing only this known client-generated setting.
    sql = restore_path |> File.read!() |> String.replace(~r/^SET transaction_timeout = 0;\n/m, "")
    File.write!(restore_path, sql)

    try do
      command!(
        "psql",
        psql_args(database) ++ ["-v", "ON_ERROR_STOP=1", "-f", restore_path],
        root
      )
    after
      File.rm(restore_path)
    end
  end

  defp base_cache_path(root, base_sha, migration_dir) do
    hash =
      migration_dir
      |> Path.join("**/*.{exs,sql}")
      |> Path.wildcard()
      |> Enum.sort()
      |> Enum.map_join(fn path -> Path.relative_to(path, migration_dir) <> sha256_file(path) end)
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.encode16(case: :lower)
      |> String.slice(0, 16)

    Path.join([root, "tmp", "migration-rehearsal", "cache", "#{base_sha}-#{hash}.dump"])
  end

  @doc false
  @spec fixture_paths(Path.t(), [String.t()]) :: map()
  def fixture_paths(root, tenant_columns) do
    # Select for the database being upgraded, which can precede SaaS retirement.
    # Released SQL fixtures remain immutable; never strip legacy data at load time.
    fixture_id =
      if "subscription_status" in tenant_columns do
        "legacy_dirty_upgrade_v2"
      else
        "legacy_dirty_upgrade_v3"
      end

    dir =
      Path.join([
        root,
        "apps",
        "backfill_core",
        "test",
        "fixtures",
        "migration_fixtures",
        fixture_id
      ])

    %{
      id: fixture_id,
      manifest: Path.join(dir, "manifest.json"),
      sql: Path.join(dir, "fixture.sql")
    }
  end

  defp migrate!(root, database, migration_path) do
    compile_opts =
      if System.get_env("BACKFILL_PR_PRECOMPILED") == "true", do: ["--no-compile"], else: []

    command!(
      "mix",
      [
        "ecto.migrate",
        "--repo",
        "Backfill.Repo",
        "--migrations-path",
        migration_path,
        "--quiet"
      ] ++ compile_opts,
      Path.join(root, "apps/backfill_core"),
      db_env(database)
    )
  end

  defp create_database!(database, root) do
    drop_database(database, root)
    command!("createdb", postgres_args() ++ [database], root)
  end

  defp drop_database(database, root) do
    System.cmd("dropdb", postgres_args() ++ ["--if-exists", database],
      cd: root,
      env: postgres_env(),
      stderr_to_stdout: true
    )
  end

  defp capture_snapshot(database, root) do
    database
    |> query_json(MigrationSnapshot.sql(), root)
  end

  defp capture_table_sizes(database, root) do
    query_json(
      database,
      """
      SELECT COALESCE(json_object_agg(relname, bytes), '{}'::json)::text
      FROM (
        SELECT c.relname, pg_total_relation_size(c.oid) AS bytes
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND c.relkind = 'r'
        ORDER BY c.relname
      ) sizes
      """,
      root
    )
  end

  defp capture_locks(database, root) do
    query_json(
      database,
      """
      SELECT json_build_object(
        'ungranted', count(*) FILTER (WHERE NOT granted),
        'access_exclusive', count(*) FILTER (WHERE mode = 'AccessExclusiveLock')
      )::text
      FROM pg_locks
      WHERE database = (SELECT oid FROM pg_database WHERE datname = current_database())
      """,
      root
    )
  end

  defp capture_rls(database, root) do
    query_json(
      database,
      """
      SELECT json_build_object(
        'tables_checked', count(*),
        'invalid_tenant_tables', COALESCE(json_agg(relname) FILTER (
          WHERE NOT relrowsecurity OR NOT relforcerowsecurity OR NOT has_policy
        ), '[]'::json)
      )::text
      FROM (
        SELECT c.relname, c.relrowsecurity, c.relforcerowsecurity,
               EXISTS (
                 SELECT 1 FROM pg_policies p
                 WHERE p.schemaname = n.nspname AND p.tablename = c.relname
                   AND p.policyname = 'tenant_isolation'
               ) AS has_policy
        FROM pg_class c
        JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public' AND c.relkind IN ('r', 'p')
          AND (c.relname = 'tenants' OR EXISTS (
            SELECT 1 FROM information_schema.columns col
            WHERE col.table_schema = n.nspname AND col.table_name = c.relname
              AND col.column_name = 'tenant_id'
          ))
      ) tenant_tables
      """,
      root
    )
  end

  defp query_json(database, sql, root) do
    output =
      command!("psql", psql_args(database) ++ ["--tuples-only", "--no-align", "-c", sql], root)

    Jason.decode!(String.trim(output))
  end

  defp write_result(result, evidence_dir) do
    EvidenceWriter.write_json!(result, Path.join(evidence_dir, "migration-rehearsal.json"))

    summary = """
    # Migration rehearsal

    - Status: **#{result["status"]}**
    - Base: `#{result["base_ref"]}` (`#{result["base_sha"]}`)
    - Changed migrations: #{length(result["changed_migrations"] || [])}
    - Message: #{result["message"] || "fresh install and upgrade evidence captured"}
    """

    File.mkdir_p!(evidence_dir)
    File.write!(Path.join(evidence_dir, "migration-summary.md"), summary)
  end

  defp stringify_finding(finding) do
    finding
    |> Map.update!(:path, &Path.relative_to(&1, Paths.project_root()))
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
  end

  defp sha256_file(path) do
    path
    |> File.read!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp git!(root, args), do: command!("git", args, root)

  defp command!(command, args, root, extra_env \\ []) do
    env = extra_env ++ postgres_env()

    case System.cmd(command, args, cd: root, env: env, stderr_to_stdout: true) do
      {output, 0} -> output
      {output, status} -> raise "#{command} failed (#{status}): #{String.slice(output, 0, 4_000)}"
    end
  end

  defp postgres_args do
    ["--host", db_host(), "--username", db_user()]
  end

  defp psql_args(database), do: postgres_args() ++ ["--dbname", database]

  defp postgres_env, do: [{"PGPASSWORD", db_password()}]

  defp db_env(database) do
    [
      {"MIX_ENV", "test"},
      {"DB_NAME", database},
      {"DB_HOST", db_host()},
      {"DB_USER", db_user()},
      {"DB_PASSWORD", db_password()}
    ]
  end

  defp db_host, do: System.get_env("DB_HOST") || "localhost"
  defp db_user, do: System.get_env("MIGRATION_DB_USER") || System.get_env("DB_USER") || "postgres"

  defp db_password,
    do: System.get_env("MIGRATION_DB_PASSWORD") || System.get_env("DB_PASSWORD") || "postgres"
end
