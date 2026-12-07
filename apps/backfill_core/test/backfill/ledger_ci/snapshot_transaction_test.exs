# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.SnapshotTransactionTest do
  use ExUnit.Case, async: false

  alias Backfill.LedgerCI.SnapshotTransaction
  alias Backfill.Repo
  alias Ecto.Adapters.SQL
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    owner = Sandbox.start_owner!(Repo, sandbox: false, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
    :ok
  end

  test "top-level snapshot transaction observes repeatable-read isolation" do
    assert {:ok, "repeatable read"} =
             SnapshotTransaction.run(fn ->
               [[isolation]] = SQL.query!(Repo, "SHOW transaction_isolation", []).rows
               isolation
             end)
  end

  test "nested snapshot transaction requires repeatable-read isolation" do
    assert {:ok, {:ok, "repeatable read"}} =
             SnapshotTransaction.run(fn ->
               SnapshotTransaction.run(fn ->
                 [[isolation]] = SQL.query!(Repo, "SHOW transaction_isolation", []).rows
                 isolation
               end)
             end)
  end

  test "nested snapshot transaction accepts stronger serializable isolation" do
    assert {:ok, {:ok, "serializable"}} =
             Repo.transaction(
               fn ->
                 SQL.query!(Repo, "SET TRANSACTION ISOLATION LEVEL SERIALIZABLE", [])

                 SnapshotTransaction.run(fn ->
                   [[isolation]] = SQL.query!(Repo, "SHOW transaction_isolation", []).rows
                   isolation
                 end)
               end,
               timeout: :infinity
             )
  end

  test "nested snapshot transaction fails closed at read-committed isolation" do
    assert_raise ArgumentError,
                 "snapshot transaction requires repeatable read, got: \"read committed\"",
                 fn ->
                   Repo.transaction(fn -> SnapshotTransaction.run(fn -> :unreachable end) end)
                 end
  end

  test "DataCase marker fails closed when repeatable-read tag is missing" do
    Process.put(:backfill_data_case_sandbox_transaction, true)

    try do
      assert_raise ArgumentError,
                   "snapshot transaction requires repeatable read, got: \"read committed\"",
                   fn -> SnapshotTransaction.run(fn -> :unreachable end) end
    after
      Process.delete(:backfill_data_case_sandbox_transaction)
    end
  end
end
