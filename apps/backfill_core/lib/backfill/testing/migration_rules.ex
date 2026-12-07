# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.MigrationRules do
  @moduledoc "Static, conservative rules that route risky migrations into upgrade rehearsal."

  @copyright_header ~r/\A(?:\#|--) Copyright \d{4} Backfill, Inc\. (?:All rights reserved\.|SPDX-License-Identifier: AGPL-3\.0-only)\r?\n/

  @type finding :: %{
          code: String.t(),
          severity: String.t(),
          path: Path.t(),
          line: pos_integer(),
          message: String.t()
        }

  @rules [
    {"MIG001", "error", ~r/COALESCE\s*\([^\n]*['\"]USD['\"]/i,
     "currency backfill uses an implicit USD fallback"},
    {"MIG002", "error",
     ~r/(?:\b(?:[a-z0-9_]+\.)*[a-z0-9_]*(?:exchange|fx|conversion)[a-z0-9_]*_rate\b\s*=\s*(?:1(?:\.0+)?(?![0-9.])|['\"]1(?:\.0+)?['\"])|COALESCE\s*\(\s*\b(?:[a-z0-9_]+\.)*[a-z0-9_]*(?:exchange|fx|conversion)[a-z0-9_]*_rate\b\s*,\s*(?:1(?:\.0+)?(?![0-9.])|['\"]1(?:\.0+)?['\"])\s*\))/i,
     "exchange rate is assigned 1 without same-currency proof"},
    {"MIG003", "error", ~r/(?:SET\s+NOT\s+NULL|modify\s+[^\n]+null:\s*false)/i,
     "NOT NULL is introduced; upgrade evidence must prove every legacy row is classified"},
    {"MIG004", "error",
     ~r/(?:drop(?:_if_exists)?\s+table\s*\(|drop\s+(?:table|column)\b|remove\s*(?:\(|:))/i,
     "destructive schema change requires an approved contract phase and rollback plan"},
    {"MIG005", "warning", ~r/(?:ALTER\s+COLUMN[^\n]+TYPE|modify\s+[^\n]+type:)/i,
     "column type rewrite may lock or rewrite a large table"}
  ]

  @spec check([Path.t()]) :: [finding()]
  def check(paths) do
    sql_paths = Enum.filter(paths, &(Path.extname(&1) == ".sql"))

    Enum.flat_map(paths, fn path ->
      contents = path |> File.read!() |> forward_migration()

      approved_destructive_contract? =
        String.contains?(contents, "# backfill:migration-contract-approved:") and
          String.contains?(contents, "# backfill:migration-rollback:")

      regex_findings =
        @rules
        |> Enum.flat_map(&find_matches(path, contents, &1))
        |> Enum.reject(&(&1.code == "MIG004" and approved_destructive_contract?))

      regex_findings ++
        tenant_table_findings(path, contents) ++ history_mutation_findings(path, contents)
    end) ++ Enum.flat_map(Enum.group_by(sql_paths, &Path.dirname/1), &sql_tenant_findings/1)
  end

  # The baseline creates tables and policies in separate SQL files in one migration.
  # Include the companion even when a change touches only one side of that pair.
  defp sql_tenant_findings({dir, paths}) do
    companions =
      if Path.basename(dir) == "baseline",
        do: Path.wildcard(Path.join(dir, "{policies,tables}.sql")),
        else: []

    files = Map.new(Enum.uniq(paths ++ companions), &{&1, File.read!(&1)})
    protections = Enum.map_join(files, "\n", fn {_path, sql} -> sql end)

    for {path, sql} <- files,
        [_, table, columns] <-
          Regex.scan(
            ~r/CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([\w."]+)\s*\(([^;]+?)\)\s*;/is,
            sql
          ),
        Regex.match?(~r/(?:^|,)\s*"?tenant_id"?\s/i, columns) or
          table |> String.split(".") |> List.last() |> String.trim(~s(")) == "tenants",
        missing_sql_rls?(protections, table) do
      finding(
        "MIG006",
        "error",
        path,
        1,
        "#{table} must enable and force RLS with tenant_isolation"
      )
    end
  end

  defp missing_sql_rls?(sql, table) do
    name = Regex.escape(table)
    alter = "ALTER\\s+TABLE\\s+(?:ONLY\\s+)?#{name}\\s+"

    Enum.any?(
      [
        "#{alter}ENABLE\\s+ROW\\s+LEVEL\\s+SECURITY",
        "#{alter}FORCE\\s+ROW\\s+LEVEL\\s+SECURITY",
        "CREATE\\s+POLICY\\s+\"?tenant_isolation\"?\\s+ON\\s+#{name}(?=\\s)"
      ],
      fn pattern -> not Regex.match?(Regex.compile!(pattern, "i"), sql) end
    )
  end

  @spec failed?([finding()]) :: boolean()
  def failed?(findings), do: Enum.any?(findings, &(&1.severity == "error"))

  @doc "Compares migration source while ignoring only its leading Backfill copyright notice."
  @spec changed?(String.t(), String.t()) :: boolean()
  def changed?(base_contents, current_contents) do
    String.replace(base_contents, @copyright_header, "") !=
      String.replace(current_contents, @copyright_header, "")
  end

  defp find_matches(path, contents, {code, severity, regex, message}) do
    Regex.scan(regex, contents, return: :index)
    |> Enum.map(fn [{offset, _length} | _captures] ->
      finding(code, severity, path, line_number(contents, offset), message)
    end)
  end

  defp tenant_table_findings(path, contents) do
    creates_tenant_table? =
      Regex.match?(~r/create\s+table\s*\([^\n]+/i, contents) and
        Regex.match?(~r/(?:add|attribute)\s*\(?\s*:tenant_id/i, contents)

    complete_rls? =
      String.contains?(contents, "ENABLE ROW LEVEL SECURITY") and
        String.contains?(contents, "FORCE ROW LEVEL SECURITY") and
        Regex.match?(~r/CREATE POLICY tenant_isolation\b/i, contents)

    if creates_tenant_table? and not complete_rls? do
      [
        finding(
          "MIG006",
          "error",
          path,
          1,
          "new tenant table must enable and force RLS with tenant_isolation"
        )
      ]
    else
      []
    end
  end

  defp history_mutation_findings(path, contents) do
    mutates_history? =
      Regex.match?(
        ~r/UPDATE\s+(?:finance_|canonical_|document_|source_)[a-z0-9_]+/i,
        contents
      )

    classified? =
      Regex.match?(~r/(classif|quarant|checksum|ambiguous|evidence)/i, contents)

    if mutates_history? and not classified? do
      [
        finding(
          "MIG007",
          "error",
          path,
          1,
          "accounting-history update lacks classification, quarantine, or evidence checksum"
        )
      ]
    else
      []
    end
  end

  defp finding(code, severity, path, line, message) do
    %{code: code, severity: severity, path: path, line: line, message: message}
  end

  # Production rollback is an operational decision, and destructive rollback steps are
  # expected for additive migrations. Static safety rules apply to the deployed direction.
  defp forward_migration(contents) do
    Regex.replace(~r/^\s*def down do\b[\s\S]*\z/m, contents, "")
  end

  defp line_number(contents, offset) do
    contents
    |> binary_part(0, offset)
    |> String.split("\n")
    |> length()
  end
end
