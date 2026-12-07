# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.DimensionFilter do
  @moduledoc """
  Shared dimension filtering logic for ledger reports.

  Dimensions are stored as JSONB maps on journal entry lines and support
  filtering by class, location, or custom dimension keys.

  ## Example dimensions structure

      %{
        "class" => "retail",
        "location" => "us-west"
      }

  ## Filtering

  Reports can be filtered by one or more dimension key-value pairs:

      [class: "retail", location: "us-west"]

  This will filter journal entry lines where `dimensions @> '{"class": "retail", "location": "us-west"}'`
  """

  import Ecto.Query, only: [where: 3, dynamic: 2]

  @doc """
  Applies dimension filters to an Ecto query on journal entry lines.

  ## Parameters

    * `query` - An Ecto query that includes JournalEntryLine (aliased as `l`)
    * `dimensions` - A keyword list or map of dimension key-value pairs to filter by

  ## Examples

      iex> apply_dimension_filter(query, [class: "retail"])
      # Returns query filtered by dimensions @> '{"class": "retail"}'

      iex> apply_dimension_filter(query, %{"location" => "us-west"})
      # Returns query filtered by dimensions @> '{"location": "us-west"}'

      iex> apply_dimension_filter(query, nil)
      # Returns query unchanged
  """
  def apply_dimension_filter(query, nil), do: query
  def apply_dimension_filter(query, dimensions) when dimensions == %{}, do: query
  def apply_dimension_filter(query, dimensions) when dimensions == [], do: query

  def apply_dimension_filter(query, dimensions) when is_list(dimensions) do
    apply_dimension_filter(query, Map.new(dimensions, fn {k, v} -> {to_string(k), v} end))
  end

  def apply_dimension_filter(query, dimensions) when is_map(dimensions) do
    # Filter out nil values
    dimensions = Map.reject(dimensions, fn {_k, v} -> is_nil(v) or v == "" end)

    if map_size(dimensions) == 0 do
      query
    else
      # Use JSONB containment operator @>
      where(query, [l], fragment("? @> ?", l.dimensions, ^dimensions))
    end
  end

  @doc """
  Builds a dynamic fragment for dimension filtering that can be combined with other conditions.

  ## Parameters

    * `binding` - The binding name for the journal entry line table (e.g., `:l`)
    * `dimensions` - A keyword list or map of dimension key-value pairs

  ## Returns

    A dynamic query fragment or `true` if no filters provided.
  """
  def build_dimension_condition(dimensions) when is_nil(dimensions), do: dynamic([l], true)
  def build_dimension_condition(dimensions) when dimensions == %{}, do: dynamic([l], true)
  def build_dimension_condition(dimensions) when dimensions == [], do: dynamic([l], true)

  def build_dimension_condition(dimensions) when is_list(dimensions) do
    build_dimension_condition(Map.new(dimensions, fn {k, v} -> {to_string(k), v} end))
  end

  def build_dimension_condition(dimensions) when is_map(dimensions) do
    dimensions = Map.reject(dimensions, fn {_k, v} -> is_nil(v) or v == "" end)

    if map_size(dimensions) == 0 do
      dynamic([l], true)
    else
      dynamic([l], fragment("? @> ?", l.dimensions, ^dimensions))
    end
  end

  @doc """
  Extracts dimension filter parameters from a params map.

  Looks for keys prefixed with `dimension_` or a `dimensions` map.

  ## Examples

      iex> extract_dimension_params(%{"dimension_class" => "retail", "dimension_location" => "us"})
      %{"class" => "retail", "location" => "us"}

      iex> extract_dimension_params(%{"dimensions" => %{"class" => "retail"}})
      %{"class" => "retail"}

      iex> extract_dimension_params(%{"other" => "value"})
      %{}
  """
  def extract_dimension_params(params) when is_map(params) do
    # Check for explicit dimensions map first
    explicit_dims = Map.get(params, "dimensions", %{})

    # Then look for dimension_ prefixed keys
    prefixed_dims =
      params
      |> Enum.filter(fn {k, _v} -> is_binary(k) and String.starts_with?(k, "dimension_") end)
      |> Enum.map(fn {k, v} -> {String.replace_prefix(k, "dimension_", ""), v} end)
      |> Map.new()

    # Merge, with explicit dimensions taking precedence
    Map.merge(prefixed_dims, explicit_dims)
    |> Map.reject(fn {_k, v} -> is_nil(v) or v == "" end)
  end

  @doc """
  Returns a list of common dimension keys for UI purposes.
  """
  def common_dimension_keys do
    ["class", "location", "project", "cost_center"]
  end
end
