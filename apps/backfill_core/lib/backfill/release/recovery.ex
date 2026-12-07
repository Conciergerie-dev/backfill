# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.Recovery do
  @moduledoc "Read-only whole-database evidence, run with maintenance access and the app stopped."

  alias Backfill.Platform.VaultKeyIsolation
  alias Backfill.Vault
  alias Backfill.Vault.Surfaces
  alias Ecto.Adapters.SQL

  @doc "Checks every encrypted value and fingerprints every public table without starting workers."
  def snapshot!(repo) do
    {:ok, snapshot} =
      repo.transaction(
        fn ->
          SQL.query!(repo, "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ, READ ONLY", [])
          SQL.query!(repo, "SET LOCAL row_security = off", [])
          encrypted = verify_credentials!(repo)

          tables =
            SQL.query!(
              repo,
              "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename",
              []
            ).rows

          fingerprints =
            Map.new(tables, fn [table] -> {table, fingerprint_table(repo, table)} end)

          %{schema_version: 1, tables: fingerprints, decrypted: encrypted}
        end,
        timeout: :infinity
      )

    snapshot
  end

  @doc "Validates stored credentials inside a maintenance transaction, without reading business tables."
  def verify_credentials!(repo) do
    Surfaces.validate_schema!(repo)
    :ok = VaultKeyIsolation.verify(repo)
    Map.new(Surfaces.all(), &{&1.name, decrypt_surface!(repo, &1)})
  end

  defp decrypt_surface!(repo, surface) do
    query =
      "SELECT " <>
        quote_identifier(surface.ciphertext_column) <>
        " FROM " <>
        quote_identifier(surface.table) <>
        " WHERE " <> quote_identifier(surface.ciphertext_column) <> " IS NOT NULL"

    repo
    |> SQL.stream(query, [], max_rows: 250)
    |> Stream.flat_map(& &1.rows)
    |> Enum.reduce(0, fn [ciphertext], count ->
      case Vault.decrypt(ciphertext) do
        {:ok, plaintext} when is_binary(plaintext) -> count + 1
        _ -> raise "Recovery decryption failed on #{surface.name}"
      end
    end)
  end

  defp fingerprint_table(repo, table) do
    query =
      "SELECT to_jsonb(t)::text FROM " <>
        quote_identifier(table) <> " t ORDER BY to_jsonb(t)::text COLLATE \"C\""

    {count, hash} =
      repo
      |> SQL.stream(query, [], max_rows: 250)
      |> Enum.reduce({0, :crypto.hash_init(:sha256)}, fn batch, {count, hash} ->
        hash =
          Enum.reduce(batch.rows, hash, fn [row], hash ->
            :crypto.hash_update(hash, [row, <<0>>])
          end)

        {count + batch.num_rows, hash}
      end)

    %{rows: count, sha256: hash |> :crypto.hash_final() |> Base.encode16(case: :lower)}
  end

  defp quote_identifier(value), do: "\"" <> String.replace(value, "\"", "\"\"") <> "\""
end
