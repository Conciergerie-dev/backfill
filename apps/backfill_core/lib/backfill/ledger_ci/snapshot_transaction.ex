# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.SnapshotTransaction do
  @moduledoc """
  Runs manifest capture and policy execution against one repeatable-read snapshot.

  PostgreSQL requires the isolation level to be selected before the transaction's
  first query. The top-level path therefore issues `SET TRANSACTION` as the first
  statement in the transaction callback instead of relying on unsupported Repo
  transaction options.
  """

  alias Backfill.Repo

  @isolation_sql "SET TRANSACTION ISOLATION LEVEL REPEATABLE READ"

  @doc """
  Runs `fun` in a repeatable-read transaction.

  A caller that is already inside a transaction must have established repeatable
  read before invoking this boundary; PostgreSQL cannot safely upgrade an active
  transaction after other statements have observed data.
  """
  @spec run((-> result)) :: {:ok, result} | {:error, term()} when result: term()
  if Application.compile_env(:backfill_core, :environment) == :test do
    def run(fun) when is_function(fun, 0) do
      if Process.get(:backfill_data_case_sandbox_transaction) == true do
        assert_repeatable_read!()
        Repo.transaction(fun)
      else
        case transaction_isolation() do
          "repeatable read" -> Repo.transaction(fun)
          _isolation -> run_with_transaction_state(fun)
        end
      end
    end
  else
    def run(fun) when is_function(fun, 0), do: run_with_transaction_state(fun)
  end

  @doc "Selects the snapshot isolation level before entering a reversible tenant scope."
  def run(tenant_id, fun) when is_binary(tenant_id) and is_function(fun, 0) do
    run(fn -> Repo.with_tenant(tenant_id, fun) end)
  end

  @doc "Asserts that the caller already owns an active repeatable-read transaction."
  @spec assert_active!() :: :ok
  def assert_active! do
    if Repo.in_transaction?() do
      assert_repeatable_read!()
    else
      raise ArgumentError, "snapshot transaction requires an active transaction"
    end
  end

  defp run_with_transaction_state(fun) do
    if Repo.in_transaction?() do
      assert_repeatable_read!()
      Repo.transaction(fun)
    else
      Repo.transaction(fn ->
        Repo.query!(@isolation_sql, [])
        fun.()
      end)
    end
  end

  defp assert_repeatable_read! do
    case transaction_isolation() do
      isolation when isolation in ["repeatable read", "serializable"] ->
        :ok

      isolation ->
        raise ArgumentError,
              "snapshot transaction requires repeatable read, got: #{inspect(isolation)}"
    end
  end

  defp transaction_isolation do
    [[isolation]] = Repo.query!("SHOW transaction_isolation", []).rows
    isolation
  end
end
