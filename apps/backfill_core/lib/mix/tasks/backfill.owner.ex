# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Owner do
  @shortdoc "Provision the first owner or recover an existing identity locally"
  @moduledoc """
  Run `mix backfill.owner bootstrap` or `mix backfill.owner recover` locally.

  Set BACKFILL_OPERATOR_EMAIL and BACKFILL_OPERATOR_PASSWORD_FILE (a UTF-8 file
  containing the new password). Bootstrap also requires BACKFILL_OPERATOR_COMPANY.
  Recovery preserves TOTP unless BACKFILL_OPERATOR_RESET_TOTP=true is explicit.
  Passwords must not appear in command arguments or command output.

  Releases use `bin/backfill rpc 'Backfill.Release.owner_bootstrap()'` or
  `bin/backfill rpc 'Backfill.Release.owner_recover()'` with the same variables
  configured on the running instance. Delete the password file after success.
  """
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  @impl Mix.Task
  def run([operation]) when operation in ["bootstrap", "recover"] do
    Mix.Task.run("app.start")

    case operation do
      "bootstrap" -> Backfill.Release.owner_bootstrap()
      "recover" -> Backfill.Release.owner_recover()
    end
  end

  def run(_), do: Mix.raise("Usage: mix backfill.owner bootstrap|recover")
end
