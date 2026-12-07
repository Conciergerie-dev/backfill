# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Evidence do
  @moduledoc "Versioned, machine-readable result of a scenario or PR verification run."

  alias Backfill.Testing.{JsonSchema, Paths, Scenario}

  @schema_version 1

  @spec new(String.t(), Scenario.t(), keyword()) :: map()
  def new(run_id, %Scenario{} = scenario, opts \\ []) do
    %{
      "schema_version" => @schema_version,
      "run_id" => run_id,
      "status" => "running",
      "started_at" => iso8601(Keyword.get(opts, :started_at, DateTime.utc_now())),
      "finished_at" => nil,
      "scenario" => %{
        "id" => scenario.id,
        "hash" => scenario.hash,
        "source" => scenario.source_path
      },
      "checks" => [],
      "artifacts" => [],
      "metadata" => normalize(Keyword.get(opts, :metadata, %{}))
    }
  end

  @spec add_check(map(), map()) :: map()
  def add_check(evidence, check) when is_map(evidence) and is_map(check) do
    normalized =
      check
      |> normalize()
      |> Map.put_new("severity", "error")
      |> Map.put_new("message", "")

    Map.update!(evidence, "checks", &(&1 ++ [normalized]))
  end

  @spec add_artifact(map(), map()) :: map()
  def add_artifact(evidence, artifact) when is_map(evidence) and is_map(artifact) do
    Map.update!(evidence, "artifacts", &(&1 ++ [normalize(artifact)]))
  end

  @spec finish(map(), DateTime.t()) :: map()
  def finish(evidence, finished_at \\ DateTime.utc_now()) when is_map(evidence) do
    status =
      if Enum.any?(evidence["checks"], fn check ->
           check["severity"] == "error" and check["status"] in ["failed", "error"]
         end) do
        "failed"
      else
        "passed"
      end

    evidence
    |> Map.put("status", status)
    |> Map.put("finished_at", iso8601(finished_at))
  end

  @spec validate(map()) :: :ok | {:error, [map()]}
  def validate(evidence), do: JsonSchema.validate(evidence, Paths.evidence_schema_path())

  defp iso8601(%DateTime{} = value), do: DateTime.to_iso8601(value)

  defp normalize(value) do
    value
    |> Jason.encode!()
    |> Jason.decode!()
  end
end
