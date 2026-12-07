# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Browser.Verify do
  @moduledoc "Runs the accounting and operations oracle after full-stack browser mutations."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.{BrowserHarness, EvidenceWriter}

  @shortdoc "Verify a browser journey's resulting company"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.start")

    {opts, _positional} =
      OptionParser.parse!(args, strict: [manifest: :string, evidence: :string])

    manifest_path = opts[:manifest] || Mix.raise("--manifest is required")
    evidence_dir = opts[:evidence] || Mix.raise("--evidence is required")
    manifest = manifest_path |> File.read!() |> Jason.decode!()

    case BrowserHarness.verify(manifest, evidence_dir) do
      {:ok, result} ->
        EvidenceWriter.write_json!(result, Path.join(evidence_dir, "result.json"))
        Mix.shell().info(~s({"status":"passed"}))

      {:error, reason} ->
        Mix.raise("post-browser verification failed: #{inspect(reason)}")
    end
  end
end
