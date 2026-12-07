# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vault.Surfaces do
  @moduledoc "Authoritative live-schema inventory for Backfill.Vault ciphertext."

  alias Backfill.Vault.Surface
  alias Ecto.Adapters.SQL

  @surfaces [
    %Surface{
      name: "users.totp_secret",
      table: "users",
      ciphertext_column: "totp_secret",
      primary_key_type: :uuid,
      scope: :global,
      nullable?: true
    },
    %Surface{
      name: "tenants.encrypted_tax_id",
      table: "tenants",
      ciphertext_column: "encrypted_tax_id",
      primary_key_type: :uuid,
      scope: :tenant_root,
      nullable?: true
    },
    %Surface{
      name: "tenant_secrets.encrypted_value",
      table: "tenant_secrets",
      ciphertext_column: "encrypted_value",
      primary_key_type: :uuid,
      scope: :tenant
    },
    %Surface{
      name: "source_payloads.encrypted_payload",
      table: "source_payloads",
      ciphertext_column: "encrypted_payload",
      primary_key_type: :uuid,
      scope: :tenant
    },
    %Surface{
      name: "outbound_webhook_endpoints.secret",
      table: "outbound_webhook_endpoints",
      ciphertext_column: "secret",
      primary_key_type: :uuid,
      scope: :tenant
    },
    %Surface{
      name: "vault_key_isolation_canaries.ciphertext",
      table: "vault_key_isolation_canaries",
      ciphertext_column: "ciphertext",
      primary_key_type: :smallint,
      scope: :global
    }
  ]

  @non_vault_bytea MapSet.new([
                     {"user_auth_tokens", "token"},
                     {"api_clients", "token_hash"},
                     {"api_idempotency_records", "key_hash"},
                     {"api_idempotency_records", "request_hash"},
                     {"api_idempotency_records", "response_body"},
                     {"api_idempotency_records", "response_hash"},
                     {"vault_key_isolation_canaries", "ciphertext_sha256"}
                   ])

  @doc "Returns tenant-scoped surfaces in deterministic migration order."
  def tenant, do: Enum.reject(@surfaces, &(&1.scope == :global))

  @doc "Returns global surfaces. Includes the instance encryption-key check."
  def global, do: Enum.filter(@surfaces, &(&1.scope == :global))

  @doc "Returns every registered Vault surface."
  def all, do: @surfaces

  @doc "True when the registered ciphertext column permits NULL."
  def nullable?(surface_name) do
    Enum.any?(@surfaces, &(&1.name == surface_name and &1.nullable?))
  end

  @doc "Fails when the deployed schema differs from the reviewed bytea inventory."
  def validate_schema!(repo) do
    columns =
      SQL.query!(
        repo,
        """
        SELECT table_name, column_name, is_nullable
        FROM information_schema.columns
        WHERE table_schema = 'public' AND data_type = 'bytea'
        ORDER BY table_name, ordinal_position
        """,
        []
      ).rows

    actual = MapSet.new(columns, fn [table, column, _nullable] -> {table, column} end)

    nullability =
      Map.new(columns, fn [table, column, nullable] -> {{table, column}, nullable} end)

    registered = MapSet.new(@surfaces, &{&1.table, &1.ciphertext_column})
    unclassified = actual |> MapSet.difference(registered) |> MapSet.difference(@non_vault_bytea)
    missing = MapSet.difference(registered, actual)

    if MapSet.size(unclassified) > 0 do
      raise "unclassified public bytea columns: #{inspect(Enum.sort(unclassified))}"
    end

    if MapSet.size(missing) > 0 do
      raise "registered Vault columns missing from deployed schema: #{inspect(Enum.sort(missing))}"
    end

    Enum.each(@surfaces, fn surface ->
      expected = if surface.nullable?, do: "YES", else: "NO"

      if Map.fetch!(nullability, {surface.table, surface.ciphertext_column}) != expected do
        raise "Vault surface #{surface.name} nullability differs from the reviewed registry"
      end
    end)

    validate_primary_keys!(repo)
    validate_tenant_rls!(repo)
    :ok
  end

  defp validate_primary_keys!(repo) do
    rows =
      SQL.query!(
        repo,
        """
        SELECT table_class.relname, attribute.attname,
               format_type(attribute.atttypid, attribute.atttypmod)
        FROM pg_constraint AS pk_constraint
        INNER JOIN pg_class AS table_class ON table_class.oid = pk_constraint.conrelid
        INNER JOIN pg_namespace AS namespace ON namespace.oid = table_class.relnamespace
        INNER JOIN unnest(pk_constraint.conkey) WITH ORDINALITY AS pk_key(attnum, position) ON true
        INNER JOIN pg_attribute AS attribute
          ON attribute.attrelid = table_class.oid AND attribute.attnum = pk_key.attnum
        WHERE namespace.nspname = 'public'
          AND pk_constraint.contype = 'p'
          AND table_class.relname::text = ANY($1::text[])
        ORDER BY table_class.relname, pk_key.position
        """,
        [Enum.map(@surfaces, & &1.table)]
      ).rows
      |> Enum.group_by(fn [table, _column, _type] -> table end)

    Enum.each(@surfaces, fn surface ->
      expected = if surface.primary_key_type == :uuid, do: "uuid", else: "smallint"

      if Map.get(rows, surface.table) != [[surface.table, "id", expected]] do
        raise "Vault surface #{surface.name} requires a single-column #{expected} id primary key"
      end
    end)
  end

  defp validate_tenant_rls!(repo) do
    tables = tenant() |> Enum.map(& &1.table) |> Enum.uniq()

    rls =
      SQL.query!(
        repo,
        """
        SELECT table_class.relname, table_class.relrowsecurity, table_class.relforcerowsecurity
        FROM pg_class AS table_class
        INNER JOIN pg_namespace AS namespace ON namespace.oid = table_class.relnamespace
        WHERE namespace.nspname = 'public'
          AND table_class.relname::text = ANY($1::text[])
        """,
        [tables]
      ).rows
      |> Map.new(fn [table, enabled?, forced?] -> {table, {enabled?, forced?}} end)

    policies =
      SQL.query!(
        repo,
        """
        SELECT tablename
        FROM pg_policies
        WHERE schemaname = 'public'
          AND policyname = 'tenant_isolation'
          AND tablename = ANY($1)
        """,
        [tables]
      ).rows
      |> MapSet.new(fn [table] -> table end)

    Enum.each(tables, fn table ->
      unless Map.get(rls, table) == {true, true} and MapSet.member?(policies, table) do
        raise "Vault surface table #{table} must enable and force tenant_isolation RLS"
      end
    end)
  end
end
