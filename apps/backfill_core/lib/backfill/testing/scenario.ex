# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Scenario do
  @moduledoc """
  Loads and validates a deterministic test-company scenario.

  Scenario maps retain string keys so they can cross the Elixir/TypeScript evidence boundary
  without atom creation or key-shape drift.
  """

  alias Backfill.Testing.{JsonSchema, Paths}

  @enforce_keys [:id, :clock, :data, :hash, :source_path]
  defstruct [:id, :description, :clock, :data, :hash, :source_path, tags: []]

  @type t :: %__MODULE__{
          id: String.t(),
          description: String.t() | nil,
          clock: DateTime.t(),
          data: map(),
          hash: String.t(),
          source_path: Path.t(),
          tags: [String.t()]
        }

  @spec load(Path.t()) :: {:ok, t()} | {:error, term()}
  def load(path) when is_binary(path) do
    with {:ok, decoded} <- decode(path),
         {:ok, data} <- normalize_map(decoded),
         :ok <- validate(data),
         {:ok, clock, _offset} <- DateTime.from_iso8601(data["clock"]) do
      {:ok,
       %__MODULE__{
         id: data["id"],
         description: data["description"],
         clock: clock,
         data: data,
         hash: hash(data),
         source_path: Path.expand(path),
         tags: data["tags"] || []
       }}
    else
      {:error, %YamlElixir.ParsingError{} = error} ->
        {:error, {:invalid_yaml, error.message}}

      {:error, %YamlElixir.FileNotFoundError{} = error} ->
        {:error, {:not_found, error.message}}

      {:error, %Jason.DecodeError{} = error} ->
        {:error, {:invalid_json, Exception.message(error)}}

      {:error, :not_a_map} ->
        {:error, {:invalid_scenario, [%{path: "#", message: "must be an object"}]}}

      {:error, errors} when is_list(errors) ->
        {:error, {:invalid_scenario, errors}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec load_id(String.t(), keyword()) :: {:ok, t()} | {:error, term()}
  def load_id(id, opts \\ []) when is_binary(id) do
    scenario_dir = Keyword.get(opts, :scenario_dir, Paths.scenario_dir())

    if Regex.match?(~r/^[a-z][a-z0-9_]*$/, id) do
      load(Path.join([scenario_dir, id, "scenario.yml"]))
    else
      {:error, {:invalid_scenario_id, id}}
    end
  end

  @spec hash(map()) :: String.t()
  def hash(data) when is_map(data) do
    data
    |> canonical_term()
    |> :erlang.term_to_binary()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp decode(path) do
    case Path.extname(path) do
      ".json" -> path |> File.read() |> decode_json()
      extension when extension in [".yaml", ".yml"] -> YamlElixir.read_from_file(path)
      extension -> {:error, {:unsupported_scenario_format, extension}}
    end
  end

  defp decode_json({:ok, contents}), do: Jason.decode(contents)
  defp decode_json({:error, reason}), do: {:error, {:file_error, reason}}

  defp normalize_map(value) when is_map(value) do
    value
    |> Jason.encode!()
    |> Jason.decode()
  end

  defp normalize_map(_value), do: {:error, :not_a_map}

  defp validate(data), do: JsonSchema.validate(data, Paths.scenario_schema_path())

  defp canonical_term(value) when is_map(value) do
    value
    |> Enum.map(fn {key, nested} -> {to_string(key), canonical_term(nested)} end)
    |> Enum.sort_by(&elem(&1, 0))
    |> then(&{:map, &1})
  end

  defp canonical_term(value) when is_list(value), do: {:list, Enum.map(value, &canonical_term/1)}
  defp canonical_term(value), do: value
end
