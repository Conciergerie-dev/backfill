# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.RlsOverrides do
  @moduledoc false

  defmacro __before_compile__(_env) do
    # Ecto dispatches these straight to Queryable/Preloader rather than through
    # Repo.all/2. Streams are lazy and must be consumed inside Repo.with_tenant/2.
    operations = [
      all_by: 3,
      get: 3,
      get!: 3,
      get_by: 3,
      get_by!: 3,
      one!: 2,
      exists?: 2,
      aggregate: 3,
      aggregate: 4,
      reload: 2,
      reload!: 2,
      preload: 3,
      update_all: 3,
      delete_all: 2
    ]

    overrides =
      for {name, arity} <- operations do
        [queryable | _] = args = Macro.generate_arguments(arity, __MODULE__)

        quote do
          def unquote(name)(unquote_splicing(args)) do
            Backfill.Repo.__ensure_rls__(unquote(queryable), fn ->
              super(unquote_splicing(args))
            end)
          end
        end
      end

    quote do
      defoverridable unquote([all: 2, one: 2] ++ operations)

      def all(queryable, opts) do
        Backfill.Repo.__scoped_read__(queryable, opts, fn read -> super(read, opts) end)
      end

      def one(queryable, opts) do
        Backfill.Repo.__scoped_read__(queryable, opts, fn read -> super(read, opts) end)
      end

      unquote_splicing(overrides)
    end
  end
end

defmodule Backfill.Repo do
  use AshPostgres.Repo,
    otp_app: :backfill_core,
    adapter: Ecto.Adapters.Postgres,
    warn_on_missing_ash_functions?: false

  # Must be registered AFTER `use AshPostgres.Repo` (which registers Ecto's
  # @before_compile) so our hook runs after Ecto defines its query functions.
  @before_compile Backfill.Repo.RlsOverrides

  alias Ecto.Adapters.SQL

  @impl true
  def installed_extensions, do: ["pgcrypto"]

  @impl true
  def min_pg_version do
    %Version{major: 16, minor: 0, patch: 0}
  end

  @doc """
  Sets the current tenant for RLS policies (transaction-local).

  The setting is scoped to the current transaction and automatically resets
  when the transaction commits or rolls back. Use this for mutations and
  any code running inside a transaction (including `with_tenant/2`).

  Use `with_tenant/2` to establish a scope for raw Ecto reads and writes.
  """
  def put_tenant(nil), do: clear_tenant()

  def put_tenant(tenant_id) when is_binary(tenant_id) do
    SQL.query!(
      get_dynamic_repo(),
      "SELECT set_config('app.current_tenant', $1, true)",
      [tenant_id]
    )
  end

  @doc """
  Sets the current tenant for RLS policies (session-level).

  This low-level setting persists on the database connection until overwritten.
  Query wrappers use it only on a checked-out connection and clear it afterward.
  Application callers should use `with_tenant/2` instead.
  """
  def put_tenant_session(tenant_id) when is_binary(tenant_id) do
    SQL.query!(
      get_dynamic_repo(),
      "SELECT set_config('app.current_tenant', $1, false)",
      [tenant_id]
    )
  end

  # Legacy alias for compatibility
  def put_company(id), do: put_tenant(id)

  @doc """
  Clears the current tenant context for RLS.
  """
  def clear_tenant do
    # Use set_config with empty string instead of RESET
    # RESET doesn't work properly in some transaction contexts
    SQL.query!(get_dynamic_repo(), "SELECT set_config('app.current_tenant', '', true)", [])
  end

  @doc "Clears the transaction-local scope during cleanup if the checkout is still usable."
  def clear_tenant(:cleanup), do: restore_transaction_tenant(get_dynamic_repo(), nil)

  # Legacy alias for compatibility
  def clear_company, do: clear_tenant()

  @doc """
  Executes a function within a transaction with the RLS tenant context set.

  Passing `nil` temporarily clears both the process and database tenant scope.

  Use for raw Ecto queries that bypass Ash (e.g., ledger_explorer, account_register).
  Ash operations use `EnsureRlsTenant`/`SetRlsTenant` resource hooks automatically.

  ## Example

      Repo.with_tenant(tenant_id, fn ->
        Ecto.Adapters.SQL.query!(Repo, "SELECT ...")
      end)
  """
  def with_tenant(tenant_id, fun)
      when (is_binary(tenant_id) or is_nil(tenant_id)) and is_function(fun, 0) do
    cond do
      in_transaction?() ->
        nested_tenant_scope(tenant_id, fun)

      Ecto.Adapter.lookup_meta(get_dynamic_repo()).opts[:pool] == DBConnection.ConnectionPool ->
        # This transaction owns its lifetime. PostgreSQL restores SET LOCAL on
        # either commit or rollback, even when the callback raises.
        transaction(fn ->
          put_tenant(tenant_id)
          scoped_process(tenant_id, fun)
        end)
        |> unwrap_transaction()

      true ->
        # An ownership pool may implement this transaction with a savepoint
        # in a surrounding sandbox transaction. Restore its prior setting.
        transaction(fn -> nested_tenant_scope(tenant_id, fun) end) |> unwrap_transaction()
    end
  end

  defp nested_tenant_scope(tenant_id, fun, operation \\ :callback) do
    repo = get_dynamic_repo()

    # Capture and conditionally replace the actual connection setting in one
    # query. A nested caller can have switched tenants or rolled back a savepoint.
    %{rows: [[previous, _selected]]} =
      SQL.query!(
        repo,
        """
        WITH prior AS MATERIALIZED (
          SELECT NULLIF(current_setting('app.current_tenant', true), '') AS tenant
        )
        SELECT tenant,
               CASE WHEN tenant IS DISTINCT FROM NULLIF($1, '')
                    THEN set_config('app.current_tenant', $1, true) END
          FROM prior
        """,
        [tenant_id || ""]
      )

    if operation == :read and previous == tenant_id do
      fun.()
    else
      try do
        scoped_process(tenant_id, fun)
      after
        restore_transaction_tenant(repo, previous)
      end
    end
  end

  defp restore_transaction_tenant(repo, previous) do
    # A nested rollback may already have marked this checkout aborted.
    # DBConnection checks that state locally when a nested transaction
    # returns. Issuing SQL on an aborted checkout would disconnect it.
    meta = Ecto.Adapter.lookup_meta(repo)

    if {:ok, :ok} == meta.adapter.transaction(meta, [], fn -> :ok end) do
      SQL.query(repo, "SELECT set_config('app.current_tenant', $1, true)", [previous || ""])
    end
  end

  defp scoped_process(tenant_id, fun) do
    previous = Process.get(:current_tenant)

    try do
      restore_process_tenant(tenant_id)
      fun.()
    after
      restore_process_tenant(previous)
    end
  end

  @doc """
  Acquires a transaction-scoped advisory lock for a pair of stable values.
  """
  def advisory_xact_lock(scope, key) do
    SQL.query!(get_dynamic_repo(), "SELECT pg_advisory_xact_lock($1, $2)", [
      advisory_lock_key(scope),
      advisory_lock_key(key)
    ])

    :ok
  end

  @doc """
  Serializes canonical-version head transitions for one tenant document.

  Provenance writers and `AssignVersionSequence` acquire the same lock before
  assigning the next version sequence for a document.
  """
  def document_version_xact_lock(tenant_id, document_id) do
    SQL.query!(get_dynamic_repo(), "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))", [
      "#{tenant_id}:#{document_id}"
    ])

    :ok
  end

  @doc """
  Normalizes Ecto transaction results for functions that return tagged tuples.
  """
  def unwrap_transaction({:ok, result}), do: result
  def unwrap_transaction({:error, reason}), do: {:error, reason}

  @doc """
  Gets the current tenant ID from the Postgres session.
  """
  def current_tenant_id do
    case SQL.query(get_dynamic_repo(), "SELECT current_setting('app.current_tenant', true)", []) do
      {:ok, %{rows: [[nil]]}} -> nil
      {:ok, %{rows: [[""]]}} -> nil
      {:ok, %{rows: [[id]]}} -> id
      _ -> nil
    end
  end

  # Legacy alias for compatibility
  def current_company_id, do: current_tenant_id()

  @doc """
  Executes a function with cross-tenant lookup enabled.

  Sets the `app.cross_tenant_lookup` session variable so that RLS policies
  with the `cross_tenant_lookup` policy allow SELECT access regardless of
  the current tenant context. Used for pre-authentication lookups (API key
  resolution, webhook connection routing) where the tenant is not yet known.
  """
  def with_cross_tenant_lookup(fun) when is_function(fun, 0) do
    __MODULE__.transaction(fn ->
      [[previous_lookup]] =
        SQL.query!(
          get_dynamic_repo(),
          "SELECT current_setting('app.cross_tenant_lookup', true)",
          []
        ).rows

      previous_database_tenant = current_tenant_id()

      SQL.query!(
        get_dynamic_repo(),
        "SELECT set_config('app.cross_tenant_lookup', 'true', true)",
        []
      )

      previous_tenant = Process.delete(:current_tenant)

      try do
        clear_tenant()
        fun.()
      after
        restore_process_tenant(previous_tenant)

        SQL.query(
          get_dynamic_repo(),
          "SELECT set_config('app.current_tenant', $1, true), set_config('app.cross_tenant_lookup', $2, true)",
          [previous_database_tenant || "", previous_lookup || ""]
        )
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> raise "cross_tenant_lookup failed: #{inspect(reason)}"
    end
  end

  @doc """
  AshPostgres callback invoked at the start of every Ash transaction.

  Applies the explicit Ash transaction tenant to all statements in its callback.
  Single-record atomic writes can supply the tenant on the record instead.
  """
  @impl true
  def on_transaction_begin(%{tenant: tenant_id}) when is_binary(tenant_id),
    do: put_tenant(tenant_id)

  def on_transaction_begin(%{type: type, metadata: %{record: record}})
      when type in [:update, :destroy] do
    tenant_id =
      Map.get(record, :tenant_id) ||
        if(Map.get(record, :__struct__) == Backfill.Resources.Tenant,
          do: Map.get(record, :id)
        )

    if tenant_id do
      tenant_id = to_string(tenant_id)
      put_tenant(tenant_id)
    end
  end

  def on_transaction_begin(_reason), do: :ok

  @impl true
  def prefer_transaction_for_atomic_updates?, do: true

  @doc "Runs a Repo read under its tenant, using the typed point lookup for eligible Ash queries."
  def __scoped_read__(queryable, opts, read) do
    standalone? = not in_transaction?()
    tenant = ash_query_tenant(queryable)

    case Backfill.RepoPointRead.scoped_query(queryable, tenant, opts, standalone?) do
      nil ->
        __ensure_rls__(queryable, fn -> read.(queryable) end)

      query when standalone? ->
        checkout(fn ->
          try do
            read.(query)
          catch
            kind, reason ->
              # A failed statement rolls its changes back, including the reset
              # of a previously dirty session. Clear the same checked-out backend.
              SQL.query(
                get_dynamic_repo(),
                "SELECT set_config('app.current_tenant', '', false)",
                []
              )

              :erlang.raise(kind, reason, __STACKTRACE__)
          end
        end)

      query ->
        read.(query)
    end
  end

  # Ash's data layer carries the query tenant in its bindings. A completed Ash
  # read must never set the authority for the next raw query in this process.
  @doc "Pins the database tenant to the connection for a read or bulk mutation."
  def __ensure_rls__(queryable, fun) do
    query_tenant = ash_query_tenant(queryable)

    cond do
      in_transaction?() && is_nil(query_tenant) ->
        fun.()

      in_transaction?() ->
        nested_tenant_scope(query_tenant, fun, :read)

      true ->
        checkout(fn ->
          put_tenant_session(query_tenant || Backfill.TenantContext.current() || "")

          with_cleanup_query(fun, "SELECT set_config('app.current_tenant', '', false)", [])
        end)
    end
  end

  @doc "Runs cleanup SQL on the current checkout and preserves the callback’s original failure."
  def with_cleanup_query(fun, sql, params) do
    repo = get_dynamic_repo()

    try do
      fun.()
    catch
      kind, reason ->
        # A closed or aborted connection may reject cleanup. Preserve the
        # original error and its stack. On success the cleanup must succeed.
        SQL.query(repo, sql, params)
        :erlang.raise(kind, reason, __STACKTRACE__)
    else
      result ->
        SQL.query!(repo, sql, params)
        result
    end
  end

  defp ash_query_tenant(%{__ash_bindings__: %{context: %{data_layer: %{rls_tenant: tenant}}}}),
    do: tenant

  defp ash_query_tenant(%{__ash_bindings__: %{context: %{private: %{tenant: tenant}}}}),
    do: tenant

  defp ash_query_tenant(_queryable), do: nil

  defp restore_process_tenant(tenant_id) when tenant_id in [nil, ""],
    do: Process.delete(:current_tenant)

  defp restore_process_tenant(tenant_id) do
    Process.put(:current_tenant, tenant_id)
  end

  defp advisory_lock_key(value), do: :erlang.phash2(value, 2_147_483_647)
end
