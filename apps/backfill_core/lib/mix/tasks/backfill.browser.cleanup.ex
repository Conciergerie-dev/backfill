# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Browser.Cleanup do
  @moduledoc "Removes a browser-test actor and scenario company."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.BrowserHarness

  @shortdoc "Clean up a full-stack browser journey"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    {opts, _positional} = OptionParser.parse!(args, strict: [manifest: :string])
    path = opts[:manifest] || Mix.raise("--manifest is required")
    manifest = path |> File.read!() |> Jason.decode!()

    case BrowserHarness.cleanup(manifest["tenantId"], manifest["userId"]) do
      :ok -> Mix.shell().info(~s({"status":"passed"}))
      {:error, reason} -> Mix.raise("browser harness cleanup failed: #{inspect(reason)}")
    end
  end
end
