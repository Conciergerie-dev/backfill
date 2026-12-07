# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.ScenarioRegistry do
  @moduledoc "Discovers checked-in scenario packs without evaluating arbitrary files."

  alias Backfill.Testing.{Paths, Scenario}

  @spec list(keyword()) :: [Scenario.t()]
  def list(opts \\ []) do
    scenario_dir = Keyword.get(opts, :scenario_dir, Paths.scenario_dir())

    scenario_dir
    |> Path.join("*/scenario.yml")
    |> Path.wildcard()
    |> Enum.sort()
    |> Enum.map(fn path ->
      case Scenario.load(path) do
        {:ok, scenario} -> scenario
        {:error, reason} -> raise "invalid checked-in scenario #{path}: #{inspect(reason)}"
      end
    end)
  end
end
