# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.MapUtils do
  @moduledoc """
  Utility functions for working with maps.
  """

  @doc """
  Puts a key-value pair into a map, but only if the value is not blank.

  Blank values are: `nil`, `""`, and `[]`.

  ## Examples

      iex> maybe_put(%{a: 1}, :b, "hello")
      %{a: 1, b: "hello"}

      iex> maybe_put(%{a: 1}, :b, nil)
      %{a: 1}

      iex> maybe_put(%{a: 1}, :b, "")
      %{a: 1}

      iex> maybe_put(%{a: 1}, :b, [])
      %{a: 1}

  """
  @spec maybe_put(map(), any(), any()) :: map()
  def maybe_put(map, _key, nil), do: map
  def maybe_put(map, _key, ""), do: map
  def maybe_put(map, _key, []), do: map
  def maybe_put(map, key, value), do: Map.put(map, key, value)
end
