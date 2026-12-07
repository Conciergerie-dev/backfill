# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.Transition do
  @moduledoc """
  Serializes a document's policy transitions before taking their database snapshot.

  Reversal and replacement share one repeatable-read transaction. A failed
  transition rolls back before its failure evidence is persisted in a fresh
  transaction, while the same document lock remains held. Nested callers must
  acquire the lock before opening their own snapshot and own its rollback.
  """

  alias Backfill.LedgerCI.SnapshotTransaction
  alias Backfill.Repo

  @lock_context {__MODULE__, :document_locks}

  @doc "Holds a document lock across a caller-owned snapshot and its recovery work."
  def with_document_lock(tenant_id, document_id, fun) when is_function(fun, 0) do
    key = {self(), Repo.get_dynamic_repo(), tenant_id, document_id}
    held = Process.get(@lock_context, MapSet.new())

    cond do
      MapSet.member?(held, key) ->
        fun.()

      Repo.in_transaction?() ->
        {:error, :policy_transition_lock_required}

      true ->
        Repo.checkout(fn ->
          lock_key = "policy-transition:#{tenant_id}:#{document_id}"
          Repo.query!("SELECT pg_advisory_lock(hashtextextended($1, 0))", [lock_key])
          Process.put(@lock_context, MapSet.put(held, key))

          try do
            Repo.with_cleanup_query(fun, "SELECT pg_advisory_unlock(hashtextextended($1, 0))", [
              lock_key
            ])
          after
            Process.put(@lock_context, held)
          end
        end)
    end
  end

  @spec run(map(), (-> term()), (term() -> term())) :: term()
  def run(version, execute, failed) do
    case {Repo.in_transaction?(), document_locked?(version)} do
      {true, true} ->
        transaction(version.tenant_id, execute)

      {true, false} ->
        {:error, :policy_transition_lock_required}

      {false, _locked?} ->
        with_document_lock(version.tenant_id, version.document_id, fn ->
          run_with_recovery(version.tenant_id, execute, failed)
        end)
    end
  end

  defp run_with_recovery(tenant_id, execute, failed) do
    case transaction(tenant_id, execute) do
      {:error, reason} ->
        SnapshotTransaction.run(fn ->
          Repo.put_tenant(tenant_id)
          failed.(reason)
        end)
        |> Repo.unwrap_transaction()

      success ->
        success
    end
  end

  defp transaction(tenant_id, execute) do
    SnapshotTransaction.run(fn ->
      # A concurrent period close must precede this snapshot or wait for its
      # ledger writes. Repeatable read rejects a row changed since the snapshot.
      Repo.put_tenant(tenant_id)

      %{num_rows: 1} =
        Repo.query!("SELECT id FROM tenants WHERE id = $1 FOR SHARE", [
          Ecto.UUID.dump!(tenant_id)
        ])

      case execute.() do
        {:error, reason} -> Repo.rollback(reason)
        result -> result
      end
    end)
    |> Repo.unwrap_transaction()
  rescue
    error -> {:error, {:policy_transition_exception, error, __STACKTRACE__}}
  end

  defp document_locked?(version) do
    Process.get(@lock_context, MapSet.new())
    |> MapSet.member?({self(), Repo.get_dynamic_repo(), version.tenant_id, version.document_id})
  end
end
