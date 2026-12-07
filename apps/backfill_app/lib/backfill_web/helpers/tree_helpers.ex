# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.TreeHelpers do
  @moduledoc """
  Shared helpers for building and displaying hierarchical tree structures.

  Used by Classes, Locations, Chart of Accounts, and any other page that
  needs to display parent/child hierarchies with indentation.
  """

  @doc """
  Build a flat list of `{item, depth}` tuples from a hierarchical list.

  Items are ordered depth-first: parent, then children recursively, then siblings.
  Orphaned items (parent not in the current list) are treated as roots.

  ## Options

    * `:parent_key` - The field holding the parent reference (default: `:parent_id`)
    * `:sort_fn` - A function `(list -> sorted_list)` to sort siblings (default: sort by name ascending)

  ## Example

      items = [%{id: "1", name: "A", parent_id: nil}, %{id: "2", name: "B", parent_id: "1"}]
      build_tree(items)
      # => [{%{id: "1", ...}, 0}, {%{id: "2", ...}, 1}]
  """
  def build_tree(items, opts \\ []) do
    parent_key = Keyword.get(opts, :parent_key, :parent_id)
    sort_fn = Keyword.get(opts, :sort_fn, &default_sort/1)

    by_id = Map.new(items, &{&1.id, &1})
    children_map = Enum.group_by(items, &Map.get(&1, parent_key))

    roots =
      items
      |> Enum.filter(fn item ->
        parent = Map.get(item, parent_key)
        is_nil(parent) || !Map.has_key?(by_id, parent)
      end)
      |> sort_fn.()

    flatten_tree(roots, children_map, sort_fn, 0, [])
    |> Enum.reverse()
  end

  @doc """
  Returns true if the given item has children in the items list.
  """
  def has_children?(item, items, parent_key \\ :parent_id) do
    Enum.any?(items, &(Map.get(&1, parent_key) == item.id))
  end

  @doc """
  Get the leaf name from a fully qualified name.

      leaf_name("Travel:Airfare") => "Airfare"
      leaf_name("Retail") => "Retail"
  """
  def leaf_name(nil), do: nil

  def leaf_name(name) do
    name |> String.split(":") |> List.last()
  end

  @doc """
  Build flat options for a parent select dropdown, excluding a given item and its descendants.

  Returns a list of `{display_label, id}` tuples suitable for a `<select>`.
  """
  def parent_options(items, opts \\ []) do
    exclude_id = Keyword.get(opts, :exclude_id)
    parent_key = Keyword.get(opts, :parent_key, :parent_id)

    excluded_ids =
      if exclude_id do
        descendants(items, exclude_id, parent_key)
        |> MapSet.put(exclude_id)
      else
        MapSet.new()
      end

    tree = build_tree(items, parent_key: parent_key)

    options =
      tree
      |> Enum.reject(fn {item, _depth} -> MapSet.member?(excluded_ids, item.id) end)
      |> Enum.map(fn {item, depth} ->
        indent = String.duplicate("— ", depth)
        {"#{indent}#{item.name}", item.id}
      end)

    [{"(No parent — root level)", ""} | options]
  end

  # Recursively collect all descendant IDs
  defp descendants(items, parent_id, parent_key) do
    children = Enum.filter(items, &(Map.get(&1, parent_key) == parent_id))

    Enum.reduce(children, MapSet.new(), fn child, acc ->
      acc
      |> MapSet.put(child.id)
      |> MapSet.union(descendants(items, child.id, parent_key))
    end)
  end

  defp flatten_tree([], _children_map, _sort_fn, _depth, acc), do: acc

  defp flatten_tree([item | rest], children_map, sort_fn, depth, acc) do
    children =
      children_map
      |> Map.get(item.id, [])
      |> sort_fn.()

    acc = [{item, depth} | acc]
    acc = flatten_tree(children, children_map, sort_fn, depth + 1, acc)
    flatten_tree(rest, children_map, sort_fn, depth, acc)
  end

  defp default_sort(items) do
    Enum.sort_by(items, &(&1.name || ""))
  end
end
