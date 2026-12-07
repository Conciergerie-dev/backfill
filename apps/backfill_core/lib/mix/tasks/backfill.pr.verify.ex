# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Pr.Verify do
  @moduledoc "Runs impact-selected autonomous PR verification and writes review evidence."
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Testing.{Paths, PrVerification}

  @shortdoc "Run autonomous PR verification"

  @impl Mix.Task
  def run(args) do
    {opts, _positional} =
      OptionParser.parse!(args,
        strict: [
          base: :string,
          profile: :string,
          evidence: :string,
          compare: :string,
          json: :boolean,
          release: :boolean
        ]
      )

    evidence_dir = opts[:evidence] || Path.join(Paths.project_root(), "tmp/pr-evidence")

    verify_opts =
      [
        base: opts[:base] || "origin/main",
        profile: opts[:profile] || "auto",
        evidence_dir: evidence_dir,
        compare: opts[:compare],
        release?: opts[:release] || false
      ]
      |> Enum.reject(fn {_key, value} -> is_nil(value) end)

    case PrVerification.verify(verify_opts) do
      {:ok, manifest} -> Mix.shell().info(render(manifest, opts[:json], evidence_dir))
      {:error, manifest} -> Mix.raise(render(manifest, opts[:json], evidence_dir))
    end
  end

  defp render(manifest, true, _evidence_dir), do: Jason.encode!(manifest, pretty: true)

  defp render(manifest, _json?, evidence_dir) do
    failures =
      manifest["checks"]
      |> Enum.filter(&(&1["status"] in ["failed", "error", "quarantined"]))
      |> Enum.map_join(", ", &"#{&1["id"]} (rerun: #{&1["suggested_rerun"]})")

    if failures == "" do
      "Autonomous verification passed. Evidence: #{Path.join(evidence_dir, "summary.md")}"
    else
      "Autonomous verification failed: #{failures}. Evidence: #{Path.join(evidence_dir, "summary.md")}"
    end
  end
end
