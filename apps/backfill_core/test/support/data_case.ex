# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DataCase do
  @moduledoc """
  Runs database tests in a rollback-only PostgreSQL sandbox. Asynchronous cases
  use independent connections. Synchronous cases share one with their children.

  Tests of database administration can select an isolated maintenance sandbox.
  Mixed cases tagged `maintenance_sandbox: :app` run as `backfill_app` outside
  their explicit `with_maintenance_role/1` callbacks.
  """

  use ExUnit.CaseTemplate

  alias Backfill.Test.MaintenanceRepo
  alias Ecto.Adapters.SQL.Sandbox

  setup_all do
    :ok
  end

  using do
    quote do
      alias Backfill.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import Backfill.DataCase
    end
  end

  setup tags do
    Backfill.DataCase.setup_sandbox(tags)
    :ok
  end

  @doc """
  Sets up the sandbox based on the test tags.
  """
  def setup_sandbox(tags) do
    Process.put(:backfill_data_case_sandbox_transaction, true)

    opts =
      if isolation = tags[:sandbox_isolation] do
        [shared: not tags[:async], isolation: isolation]
      else
        [shared: not tags[:async]]
      end

    repo =
      case tags[:maintenance_sandbox] do
        nil -> Backfill.Repo
        role when role in [:app, :owner] -> MaintenanceRepo.start_for_test!(tags)
      end

    pid = Sandbox.start_owner!(repo, opts)
    on_exit(fn -> Sandbox.stop_owner(pid) end)
    if tags[:maintenance_sandbox] == :app, do: repo.query!("SET LOCAL ROLE backfill_app")
  end

  defdelegate with_maintenance_role(fun), to: MaintenanceRepo, as: :as_owner

  @doc """
  A helper that transforms changeset errors into a map of messages.

      assert {:error, changeset} = Accounts.create_user(%{password: "short"})
      assert "password is too short" in errors_on(changeset).password
      assert %{password: ["password is too short"]} = errors_on(changeset)

  """
  def errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end

  @doc """
  Asserts that the `app.current_tenant` PostgreSQL setting is set.
  """
  def assert_tenant_context_set do
    result = Backfill.Repo.query!("SELECT current_setting('app.current_tenant', true)", [])
    assert result.rows != [[""]], "Expected app.current_tenant to be set, but it was empty."
  end

  @doc """
  Executes a function as the `backfill_app` Postgres role (non-superuser).

  Switches from the superuser to `backfill_app` via `SET ROLE`, which
  activates Postgres RLS policy enforcement. Ensures `RESET ROLE` runs
  even if the function raises.

  Must be used in `async: false` tests.
  """
  def with_rls_role(fun) do
    Backfill.Repo.query!("SET ROLE backfill_app", [])

    try do
      fun.()
    after
      Backfill.Repo.query!("RESET ROLE", [])
    end
  end
end
