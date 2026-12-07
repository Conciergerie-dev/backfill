# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.MigrationRulesTest do
  use Backfill.DataCase, async: false

  alias Backfill.Repo
  alias Backfill.Testing.{MigrationRehearsal, MigrationRules, MigrationSnapshot, Paths}

  test "license-only edits do not reclassify historical migrations" do
    body = "\nexecute(\"DROP TABLE retired_runtime_state\")\n"
    original = "# Copyright 2026 Backfill, Inc. All rights reserved.\n" <> body
    licensed = "# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only\n" <> body

    refute MigrationRules.changed?(
             String.replace_prefix(original, "#", "--"),
             String.replace_prefix(licensed, "#", "--")
           )

    refute MigrationRules.changed?(original, licensed)
    assert MigrationRules.changed?(original, licensed <> "execute(\"DROP TABLE tenants\")\n")
  end

  test "migration review comments and SQL strings remain significant" do
    source = """
    # Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
    # backfill:migration-contract-approved: retired schema removal
    # backfill:migration-rollback: restore the pre-upgrade backup
    execute("DROP TABLE retired_runtime_state")
    """

    assert MigrationRules.changed?(
             source,
             String.replace(
               source,
               "# backfill:migration-rollback: restore the pre-upgrade backup\n",
               ""
             )
           )

    assert MigrationRules.changed?(source, String.replace(source, "DROP TABLE", "-- DROP TABLE"))

    assert MigrationRules.changed?(
             "execute(\"All rights reserved.\")",
             "execute(\"SPDX-License-Identifier: AGPL-3.0-only\")"
           )
  end

  test "flags unsafe currency defaults, rate coercion, constraints, and missing RLS" do
    path =
      Path.join(System.tmp_dir!(), "unsafe-migration-#{System.unique_integer([:positive])}.exs")

    File.write!(path, """
    create table(:tenant_rows) do
      add :tenant_id, :uuid
    end
    execute("UPDATE finance_journal_entries SET currency = COALESCE(currency, 'USD'), exchange_rate = 1")
    execute("ALTER TABLE finance_journal_entries ALTER COLUMN currency SET NOT NULL")
    """)

    findings = MigrationRules.check([path])
    codes = MapSet.new(findings, & &1.code)

    assert MapSet.subset?(MapSet.new(~w(MIG001 MIG002 MIG003 MIG006 MIG007)), codes)
    assert MigrationRules.failed?(findings)
  end

  @tag :tmp_dir
  test "SQL checks match protections to the tenant table across the baseline files", %{
    tmp_dir: tmp
  } do
    dir = Path.join(tmp, "baseline")
    File.mkdir!(dir)
    tables = Path.join(dir, "tables.sql")
    policies = Path.join(dir, "policies.sql")
    File.write!(tables, "CREATE TABLE public.books (id uuid, tenant_id uuid);")

    grants = """
    ALTER TABLE public.books ENABLE ROW LEVEL SECURITY;
    ALTER TABLE ONLY public.books FORCE ROW LEVEL SECURITY;
    CREATE POLICY tenant_isolation ON public.books USING (true);
    """

    File.write!(policies, grants)
    assert [] == MigrationRules.check([tables])
    File.write!(policies, String.replace(grants, "ONLY public.books", "ONLY public.other"))
    assert [%{code: "MIG006", path: ^tables}] = MigrationRules.check([policies])
  end

  test "accepts an expand migration with complete tenant RLS" do
    path =
      Path.join(System.tmp_dir!(), "safe-migration-#{System.unique_integer([:positive])}.exs")

    File.write!(path, """
    create table(:tenant_rows) do
      add :tenant_id, :uuid
    end
    execute("ALTER TABLE tenant_rows ENABLE ROW LEVEL SECURITY")
    execute("ALTER TABLE tenant_rows FORCE ROW LEVEL SECURITY")
    execute("CREATE POLICY tenant_isolation ON tenant_rows USING (tenant_id::text = current_setting('app.current_tenant', true))")
    """)

    refute MigrationRules.failed?(MigrationRules.check([path]))
  end

  test "flags Ecto destructive forms and coalesced exchange-rate defaults" do
    path =
      Path.join(
        System.tmp_dir!(),
        "destructive-migration-#{System.unique_integer([:positive])}.exs"
      )

    File.write!(path, """
    alter table(:finance_journal_entries) do
      remove :journal_entry_id
    end

    drop_if_exists table(:legacy_exchange_rates)
    execute("UPDATE finance_journal_entries SET functional_amount = amount * COALESCE(exchange_rate, 1)")
    """)

    codes = MigrationRules.check([path]) |> MapSet.new(& &1.code)

    assert MapSet.member?(codes, "MIG002")
    assert MapSet.member?(codes, "MIG004")
  end

  test "does not classify destructive rollback steps as forward migration findings" do
    path =
      Path.join(System.tmp_dir!(), "rollback-migration-#{System.unique_integer([:positive])}.exs")

    File.write!(path, """
    defmodule SafeExpandMigration do
      use Ecto.Migration

      def up do
        alter table(:tenants), do: add(:currency, :text)
      end

      def down do
        alter table(:tenants), do: remove(:currency)
      end
    end
    """)

    refute Enum.any?(MigrationRules.check([path]), &(&1.code == "MIG004"))
  end

  test "accepts an approved destructive contract with a documented rollback" do
    path =
      Path.join(
        System.tmp_dir!(),
        "approved-contract-migration-#{System.unique_integer([:positive])}.exs"
      )

    File.write!(path, """
    # backfill:migration-contract-approved: operator-approved retired schema removal
    # backfill:migration-rollback: restore the managed PostgreSQL backup/PITR point
    execute("DROP TABLE retired_runtime_state")
    """)

    refute Enum.any?(MigrationRules.check([path]), &(&1.code == "MIG004"))
  end

  test "rejects a destructive contract without both approval and rollback markers" do
    path =
      Path.join(
        System.tmp_dir!(),
        "incomplete-contract-migration-#{System.unique_integer([:positive])}.exs"
      )

    File.write!(path, """
    # backfill:migration-contract-approved: operator-approved retired schema removal
    execute("DROP TABLE retired_runtime_state")
    """)

    assert Enum.any?(MigrationRules.check([path]), &(&1.code == "MIG004"))
  end

  test "does not classify unrelated rate metrics as exchange-rate defaults" do
    path =
      Path.join(System.tmp_dir!(), "metrics-migration-#{System.unique_integer([:positive])}.exs")

    File.write!(path, "execute(\"UPDATE sync_metrics SET success_rate = 1\")")

    refute Enum.any?(MigrationRules.check([path]), &(&1.code == "MIG002"))
  end

  test "does not classify a multi-digit exchange-rate backfill as one" do
    path =
      Path.join(System.tmp_dir!(), "exchange-rate-ten-#{System.unique_integer([:positive])}.exs")

    File.write!(path, "execute(\"UPDATE entries SET exchange_rate = 10\")")

    refute Enum.any?(MigrationRules.check([path]), &(&1.code == "MIG002"))
  end

  test "classifies a qualified coalesced exchange-rate default" do
    path =
      Path.join(
        System.tmp_dir!(),
        "qualified-exchange-rate-#{System.unique_integer([:positive])}.exs"
      )

    File.write!(path, "execute(\"UPDATE entries i SET amount = COALESCE(i.exchange_rate, 1)\")")

    assert Enum.any?(MigrationRules.check([path]), &(&1.code == "MIG002"))
  end

  test "upgrade fixtures retain the columns of their source schema" do
    root = Paths.project_root()

    for {columns, fixture_id} <- [
          {["subscription_status"], "legacy_dirty_upgrade_v2"},
          {[], "legacy_dirty_upgrade_v3"}
        ] do
      fixture = MigrationRehearsal.fixture_paths(root, columns)
      manifest = fixture.manifest |> File.read!() |> Jason.decode!()

      assert fixture.id == fixture_id
      assert manifest["id"] == fixture_id
      assert manifest["immutable_after_release"]

      sql = File.read!(fixture.sql)
      assert String.contains?(sql, "subscription_status") == "subscription_status" in columns
    end
  end

  test "current legacy fixture loads verbatim on the current schema" do
    tenant_columns =
      Repo.query!("""
      SELECT column_name FROM information_schema.columns
      WHERE table_schema = 'public' AND table_name = 'tenants'
      """).rows
      |> List.flatten()

    fixture = MigrationRehearsal.fixture_paths(Paths.project_root(), tenant_columns)
    manifest = fixture.manifest |> File.read!() |> Jason.decode!()

    assert fixture.id == "legacy_dirty_upgrade_v3"

    Repo.query!("SELECT set_config('app.current_tenant', $1, true)", [
      "00000000-0000-0000-0000-00000000a001"
    ])

    fixture.sql
    |> File.read!()
    |> String.split(~r/;\s*(?:\n|$)/, trim: true)
    |> Enum.each(&Repo.query!(&1, []))

    snapshot = Repo.query!(MigrationSnapshot.sql(), []).rows |> hd() |> hd() |> Jason.decode!()

    assert Map.take(snapshot, Map.keys(manifest["expected"])) == manifest["expected"]
    assert MigrationSnapshot.validate(snapshot, snapshot)["passed"]
  end
end
