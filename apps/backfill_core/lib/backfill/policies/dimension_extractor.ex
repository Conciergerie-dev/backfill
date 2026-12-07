# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.DimensionExtractor do
  @moduledoc """
  Shared dimension extraction logic for policy packs.

  Extracts dimensions from canonical version payloads and merges them
  with line-level dimensions when building journal entry lines.

  ## Dimension Sources

  1. **Header-level dimensions**: `payload.dimensions` - applies to all lines
  2. **Line-level dimensions**: `line.dimensions` - merges with/overrides header

  ## Example Payload

      %{
        "dimensions" => %{
          "location" => "us_west",
          "class" => "retail"
        },
        "lines" => [
          %{
            "amount" => 100,
            "dimensions" => %{"project" => "q1_launch"}  # Line-specific
          }
        ]
      }

  ## Merge Behavior

  Line dimensions override header dimensions for the same key:

      header: %{"location" => "us_west", "class" => "retail"}
      line:   %{"location" => "us_east"}
      result: %{"location" => "us_east", "class" => "retail"}
  """

  @doc """
  Extracts header-level dimensions from a canonical version.

  Returns an empty map if no dimensions are present.
  """
  @spec extract_header_dimensions(map()) :: map()
  def extract_header_dimensions(canonical_version) do
    payload = Map.get(canonical_version, :payload) || %{}
    normalize_dimensions(Map.get(payload, "dimensions"))
  end

  @doc """
  Extracts dimensions from a line item (struct or map).

  Returns an empty map if no dimensions are present.
  """
  @spec extract_line_dimensions(map()) :: map()
  def extract_line_dimensions(line) when is_map(line) do
    dims =
      Map.get(line, :dimensions) ||
        Map.get(line, "dimensions")

    normalize_dimensions(dims)
  end

  def extract_line_dimensions(_), do: %{}

  @doc """
  Builds final dimensions for a journal line by merging header and line dimensions.

  Line dimensions override header dimensions for the same key.
  Additional context (like invoice_id, vendor_id) can be merged in.
  """
  @spec build_line_dimensions(map(), map(), map()) :: map()
  def build_line_dimensions(canonical_version, line, additional_context \\ %{}) do
    header_dims = extract_header_dimensions(canonical_version)
    line_dims = extract_line_dimensions(line)

    # Merge order: header < line < additional_context
    header_dims
    |> Map.merge(line_dims)
    |> Map.merge(normalize_dimensions(additional_context))
  end

  @doc """
  Builds dimensions for a header-level line (AR, AP, Cash) with optional context.
  """
  @spec build_header_line_dimensions(map(), map()) :: map()
  def build_header_line_dimensions(canonical_version, additional_context \\ %{}) do
    extract_header_dimensions(canonical_version)
    |> Map.merge(normalize_dimensions(additional_context))
  end

  # Normalize dimensions to ensure string keys and handle nil/empty
  defp normalize_dimensions(nil), do: %{}
  defp normalize_dimensions(dims) when dims == %{}, do: %{}

  defp normalize_dimensions(dims) when is_map(dims) do
    dims
    |> Enum.map(fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), v}
      {k, v} -> {k, v}
    end)
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
    |> Map.new()
  end

  defp normalize_dimensions(_), do: %{}
end
