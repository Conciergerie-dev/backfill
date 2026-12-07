# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Browser.Prepare do
  @moduledoc "Creates a browser-test actor and reconciled scenario company."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.{BrowserHarness, EvidenceWriter}

  @shortdoc "Prepare a full-stack browser journey"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")
    {opts, _positional} = OptionParser.parse!(args, strict: [output: :string])
    output = opts[:output] || Mix.raise("--output is required")

    case BrowserHarness.prepare(evidence_dir: Path.dirname(output)) do
      {:ok, manifest} ->
        EvidenceWriter.write_json!(manifest, output)
        Mix.shell().info(Jason.encode!(manifest, pretty: true))

      {:error, reason} ->
        Mix.raise("browser harness preparation failed: #{inspect(reason)}")
    end
  end
end
