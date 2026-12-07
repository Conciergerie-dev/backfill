# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.InputResolver do
  @moduledoc """
  Loads step fixtures and resolves deterministic scenario references.

  References use `${run.id}`, `${tenant.id}`, or `${alias.field}`. An exact
  reference preserves the referenced value's type; embedded references are
  converted to strings. Fixture paths cannot escape their scenario pack.
  """

  alias Backfill.Testing.RunContext

  @reference ~r/\$\{([a-z][a-z0-9_]*)(?:\.([a-z][a-z0-9_]*))?\}/

  @spec resolve_step!(map(), RunContext.t()) :: map()
  def resolve_step!(step, %RunContext{} = context) when is_map(step) do
    fixture_input = load_fixture!(step["fixture"], context.scenario.source_path)
    inline_input = step["input"] || %{}

    fixture_input
    |> deep_merge(inline_input)
    |> resolve(context)
  end

  @spec resolve(term(), RunContext.t()) :: term()
  def resolve(value, context) when is_map(value) do
    Map.new(value, fn {key, nested} -> {key, resolve(nested, context)} end)
  end

  def resolve(value, context) when is_list(value), do: Enum.map(value, &resolve(&1, context))

  def resolve(value, context) when is_binary(value) do
    case Regex.run(~r/^\$\{([a-z][a-z0-9_]*)(?:\.([a-z][a-z0-9_]*))?\}$/, value) do
      [_, alias_name, field] -> referenced_value!(context, alias_name, empty_to_nil(field))
      nil -> interpolate(value, context)
    end
  end

  def resolve(value, _context), do: value

  defp load_fixture!(nil, _scenario_path), do: %{}

  defp load_fixture!(relative_path, scenario_path) when is_binary(relative_path) do
    scenario_dir = scenario_path |> Path.dirname() |> Path.expand()
    fixture_path = Path.expand(relative_path, scenario_dir)

    unless fixture_path == scenario_dir or String.starts_with?(fixture_path, scenario_dir <> "/") do
      raise ArgumentError, "fixture path escapes scenario directory: #{relative_path}"
    end

    decoded =
      case Path.extname(fixture_path) do
        ".json" -> fixture_path |> File.read!() |> Jason.decode!()
        extension when extension in [".yaml", ".yml"] -> YamlElixir.read_from_file!(fixture_path)
        extension -> raise ArgumentError, "unsupported fixture format: #{extension}"
      end

    decoded
    |> Jason.encode!()
    |> Jason.decode!()
    |> case do
      %{} = map -> map
      _ -> raise ArgumentError, "step fixture must contain an object: #{relative_path}"
    end
  end

  defp deep_merge(left, right) do
    Map.merge(left, right, fn _key, left_value, right_value ->
      if is_map(left_value) and is_map(right_value) do
        deep_merge(left_value, right_value)
      else
        right_value
      end
    end)
  end

  defp interpolate(value, context) do
    Regex.replace(@reference, value, fn _match, alias_name, field ->
      context
      |> referenced_value!(alias_name, empty_to_nil(field))
      |> to_string()
    end)
  end

  defp referenced_value!(context, "run", "id"), do: context.run_id
  defp referenced_value!(context, "tenant", "id"), do: context.tenant.id

  defp referenced_value!(context, alias_name, nil) do
    RunContext.fetch_alias!(context, alias_name)
  end

  defp referenced_value!(context, alias_name, field) do
    value = RunContext.fetch_alias!(context, alias_name)

    case value |> Map.to_list() |> Enum.find(fn {key, _nested} -> to_string(key) == field end) do
      {_key, nested} -> nested
      nil -> raise KeyError, key: field, term: value
    end
  end

  defp empty_to_nil(""), do: nil
  defp empty_to_nil(value), do: value
end
