# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.GlMutationInventory do
  @moduledoc """
  Checks that the registry classifies GL-posting resources, actions, and callers.

      mix backfill.gl_mutation_inventory

  The check scans source code for direct writes and runs without a database.
  The registry tracks production and provenance status separately.
  """
  use Mix.Task
  use Boundary, check: [in: false, out: false]

  alias Backfill.Harness.{Diff, RuleRunner}
  alias Backfill.Provenance.GlMutationRegistry

  @shortdoc "Verify the GL mutation coverage inventory"

  @impl true
  def run(_args) do
    {:ok, repo_root} = Diff.repo_root()

    inventory_issues =
      case GlMutationRegistry.validate(repo_root) do
        :ok -> []
        {:error, issues} -> issues
      end

    bypass_findings = RuleRunner.run_all(only: ["BF003"])

    if inventory_issues == [] and bypass_findings == [] do
      Mix.shell().info("GL mutation coverage inventory is closed")
    else
      Enum.each(inventory_issues, &Mix.shell().error("inventory: #{inspect(&1)}"))

      Enum.each(bypass_findings, fn finding ->
        Mix.shell().error("#{finding.file}:#{finding.line}: #{finding.message}")
      end)

      Mix.raise("GL mutation coverage inventory has unclassified entries")
    end
  end
end
