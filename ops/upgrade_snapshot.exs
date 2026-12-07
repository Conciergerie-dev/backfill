# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# Load upgrade.ex from the selected operations bundle before evaluating this file.
# Older source releases do not contain Backfill.Release.upgrade_snapshot/0. Keep
# this entry point independent of that function and of the application supervisor.
alias Backfill.Release.Upgrade

cutoff = Upgrade.cutoff!()
{:ok, _started} = Application.ensure_all_started(:ssl)
:ok = Application.ensure_loaded(:backfill_core)

started_vault? =
  case Process.whereis(Backfill.Vault) do
    nil ->
      {:ok, _pid} = Backfill.Vault.start_link()
      true

    _pid ->
      false
  end

try do
  {:ok, _report, _started_apps} =
    Ecto.Migrator.with_repo(Backfill.Repo, &Upgrade.write!(&1, cutoff))

  IO.puts("Upgrade accounting and identity evidence completed.")
after
  if started_vault? and Process.whereis(Backfill.Vault) do
    GenServer.stop(Backfill.Vault)
  end
end
