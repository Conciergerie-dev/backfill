# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Test.MaintenanceRepo do
  @moduledoc """
  A rollback-only sandbox for synchronous tests of database maintenance.

  The application Repo stays logged in with its configured credentials. Only the
  tagged test process directs its Repo calls to this sandbox. Maintenance APIs
  that accept a repo explicitly receive this module, including raw SQL calls.
  """
  use Ecto.Repo, otp_app: :backfill_core, adapter: Ecto.Adapters.Postgres

  alias Backfill.Repo

  def start_for_test!(%{async: false}) do
    config = Repo.config()

    local_owner =
      if config[:username] == "backfill_app" do
        [username: "postgres", password: "postgres"]
      else
        config
      end

    user = System.get_env("MIGRATION_DB_USER") || local_owner[:username]
    password = System.get_env("MIGRATION_DB_PASSWORD") || local_owner[:password]

    # Ecto.Migrator requires two connections for its migration lock and runner.
    opts =
      Keyword.merge(config, username: user, password: password, name: __MODULE__, pool_size: 2)

    ExUnit.Callbacks.start_supervised!({__MODULE__, opts})
    Repo.put_dynamic_repo(__MODULE__)
    __MODULE__
  end

  @doc "Run only the privileged fixture step, restoring the previous role even on a SQL error."
  def as_owner(fun) do
    unless Repo.get_dynamic_repo() == __MODULE__,
      do: raise("This test needs a maintenance sandbox")

    # The sandbox already holds one transaction. Its per-statement savepoints
    # would release a SAVEPOINT created inside them as soon as that query ends.
    opts = [sandbox_subtransaction: false]
    [[role]] = query!("SELECT current_setting('role')").rows
    query!("SAVEPOINT maintenance_fixture", [], opts)

    try do
      query!("SET LOCAL ROLE NONE")
      result = fun.()
      query!("SELECT set_config('role', $1, true)", [role])
      query!("RELEASE SAVEPOINT maintenance_fixture", [], opts)
      result
    catch
      kind, reason ->
        query("ROLLBACK TO SAVEPOINT maintenance_fixture", [], opts)
        query("RELEASE SAVEPOINT maintenance_fixture", [], opts)
        :erlang.raise(kind, reason, __STACKTRACE__)
    end
  end
end
