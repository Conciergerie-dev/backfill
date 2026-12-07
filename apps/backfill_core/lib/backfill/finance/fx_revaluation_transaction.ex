# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.FxRevaluationTransaction do
  @moduledoc """
  Runs FX post and reversal writers in a serializable transaction.

  A caller already inside a transaction must have selected serializable
  isolation before its first query. This prevents a host from weakening the
  source-lock/revalidation boundary by nesting it in a lower isolation level.
  """

  alias Backfill.Repo
  alias Ecto.Adapters.SQL

  @isolation_sql "SET TRANSACTION ISOLATION LEVEL SERIALIZABLE"

  @spec run((-> result)) :: {:ok, result} | {:error, term()} when result: term()
  if Application.compile_env(:backfill_core, :environment) == :test do
    def run(fun) when is_function(fun, 0) do
      if Process.get(:backfill_data_case_sandbox_transaction) == true do
        assert_serializable!()
        Repo.transaction(fun)
      else
        run_with_transaction_state(fun)
      end
    end
  else
    def run(fun) when is_function(fun, 0), do: run_with_transaction_state(fun)
  end

  defp run_with_transaction_state(fun) do
    if Repo.in_transaction?() do
      assert_serializable!()
      Repo.transaction(fun)
    else
      Repo.transaction(fn ->
        SQL.query!(Repo, @isolation_sql, [])
        fun.()
      end)
    end
  end

  defp assert_serializable! do
    case transaction_isolation() do
      "serializable" ->
        :ok

      isolation ->
        raise ArgumentError,
              "FX revaluation transaction requires serializable isolation, got: #{inspect(isolation)}"
    end
  end

  defp transaction_isolation do
    [[isolation]] = SQL.query!(Repo, "SHOW transaction_isolation", []).rows
    isolation
  end
end
