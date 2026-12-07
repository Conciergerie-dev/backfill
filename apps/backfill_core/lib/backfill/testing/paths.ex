# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Paths do
  @moduledoc false

  @spec scenario_dir() :: Path.t()
  def scenario_dir do
    System.get_env("BACKFILL_SCENARIO_DIR") || find_scenario_dir!()
  end

  @spec project_root() :: Path.t()
  def project_root do
    case System.cmd("git", ["rev-parse", "--show-toplevel"], stderr_to_stdout: true) do
      {path, 0} -> String.trim(path)
      _ -> raise "Run verification from a Backfill checkout"
    end
  end

  @spec evidence_dir(String.t()) :: Path.t()
  def evidence_dir(run_id) when is_binary(run_id) do
    Path.join([project_root(), "tmp", "backfill-test-runs", run_id])
  end

  @spec scenario_schema_path() :: Path.t()
  def scenario_schema_path do
    Application.app_dir(:backfill_core, "priv/testing/scenario.schema.json")
  end

  @spec evidence_schema_path() :: Path.t()
  def evidence_schema_path do
    Application.app_dir(:backfill_core, "priv/testing/evidence.schema.json")
  end

  defp find_scenario_dir! do
    path = Path.join(project_root(), "apps/backfill_core/test/fixtures/scenarios")
    unless File.dir?(path), do: raise("Scenario fixtures not found; set BACKFILL_SCENARIO_DIR")
    path
  end
end
