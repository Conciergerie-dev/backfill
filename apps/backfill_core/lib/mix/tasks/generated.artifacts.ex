# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Generated.Artifacts do
  @moduledoc """
  Checks or syncs checked-in generated contract artifacts.

  Covers:
  - canonical JSON schema artifacts under `apps/backfill_core/priv/schemas/...`

  ## Usage

      mix generated.artifacts
      mix generated.artifacts --sync
      mix generated.artifacts --verbose

  """
  use Boundary, check: [in: false, out: false]
  use Mix.Task

  alias Backfill.GeneratedArtifacts

  @shortdoc "Checks or syncs generated schema and SDK artifacts"

  @impl Mix.Task
  def run(args) do
    {opts, _, _} =
      OptionParser.parse(args,
        switches: [sync: :boolean, verbose: :boolean]
      )

    System.put_env("SKIP_SDK_ENTITY_SPEC_CHECK", "1")
    Mix.Task.run("compile")

    sync? = Keyword.get(opts, :sync, false)
    verbose? = Keyword.get(opts, :verbose, false)

    if sync? do
      sync(verbose?)
    else
      check()
    end
  end

  defp check do
    case GeneratedArtifacts.drifted_files() do
      [] ->
        Mix.shell().info("Generated schema and SDK artifacts are up to date")

      drifted_files ->
        Mix.shell().error("Generated artifacts are out of date:")

        Enum.each(drifted_files, fn %{category: category, path: path} ->
          Mix.shell().error("  - [#{category}] #{Path.relative_to_cwd(path)}")
        end)

        Mix.raise("""
        Generated artifacts are out of date.
        Run: mix generated.artifacts --sync
        """)
    end
  end

  defp sync(verbose?) do
    paths = GeneratedArtifacts.sync!()

    Enum.each(paths, fn path ->
      if verbose? do
        Mix.shell().info("wrote #{Path.relative_to_cwd(path)}")
      end
    end)

    Mix.shell().info("Synced #{length(paths)} generated schema and SDK artifacts")
  end
end
