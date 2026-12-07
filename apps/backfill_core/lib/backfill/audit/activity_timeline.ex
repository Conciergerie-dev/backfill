# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Audit.ActivityTimeline do
  @moduledoc """
  Builds a merged timeline from audit events and canonical versions.

  Combines two data sources into a single chronological feed for the
  record-level Activity tab in detail panes.
  """

  @type timeline_item :: %{
          type: :audit | :version,
          timestamp: DateTime.t(),
          data: map(),
          summary: String.t() | nil,
          version_number: integer() | nil
        }

  @doc """
  Builds a merged timeline sorted by timestamp descending.

  Returns a list of `%{type: :audit | :version, timestamp: DateTime, data: map, summary: String}`.
  """
  @spec build(list(), list()) :: [timeline_item()]
  def build(audit_events, canonical_versions) do
    audit_items =
      audit_events
      |> Enum.with_index()
      |> Enum.map(fn {event, index} ->
        %{
          type: :audit,
          timestamp: event.inserted_at,
          data: event,
          summary: event.summary,
          version_number: nil,
          sort_index: index
        }
      end)

    version_numbers =
      canonical_versions
      |> sort_by_lineage()
      |> Enum.with_index(1)
      |> Map.new(fn {version, number} -> {version_id(version), number} end)

    version_items =
      canonical_versions
      |> sort_by_lineage()
      |> Enum.reverse()
      |> Enum.with_index()
      |> Enum.map(fn {version, index} ->
        %{
          type: :version,
          timestamp: version_timestamp(version),
          data: version,
          summary: version_summary(version),
          version_number: version_numbers[version_id(version)],
          sort_index: index
        }
      end)

    Enum.sort(audit_items ++ version_items, &timeline_item_before?/2)
  end

  defp version_summary(version) do
    version_type = Map.get(version, :version_type)
    changes = Map.get(version, :changes)

    version_type
    |> base_version_summary()
    |> maybe_append_update_fields(version_type, changes)
  end

  defp base_version_summary(:initial), do: "Record created from source"
  defp base_version_summary(:update), do: "Record updated from source"
  defp base_version_summary(:correction), do: "Record corrected"
  defp base_version_summary(:tombstone), do: "Record deleted from source"
  defp base_version_summary(_version_type), do: "Version recorded"

  defp maybe_append_update_fields(base, :update, changes)
       when is_map(changes) and map_size(changes) > 0 do
    field_names = changed_field_names(changes)

    case field_names do
      [] ->
        base

      field_names ->
        changed_fields = field_names |> Enum.take(3) |> Enum.join(", ")
        append_remaining_count("#{base}: #{changed_fields}", length(field_names) - 3)
    end
  end

  defp maybe_append_update_fields(base, _version_type, _changes), do: base

  defp changed_field_names(%{"field_changes" => field_changes}) when is_list(field_changes) do
    Enum.flat_map(field_changes, fn
      %{"field" => field} -> [field]
      %{field: field} -> [field]
      _change -> []
    end)
  end

  defp changed_field_names(changes), do: Map.keys(changes)

  defp append_remaining_count(summary, remaining) when remaining > 0,
    do: "#{summary} +#{remaining} more"

  defp append_remaining_count(summary, _remaining), do: summary

  defp version_timestamp(version) do
    Map.get(version, :recorded_at) || Map.get(version, :inserted_at)
  end

  defp timeline_item_before?(left, right) do
    case compare_timestamps(left.timestamp, right.timestamp) do
      :gt -> true
      :lt -> false
      :eq -> left.sort_index <= right.sort_index
    end
  end

  defp compare_timestamps(nil, nil), do: :eq
  defp compare_timestamps(nil, _timestamp), do: :lt
  defp compare_timestamps(_timestamp, nil), do: :gt

  defp compare_timestamps(left, right) do
    DateTime.compare(left, right)
  end

  defp sort_by_lineage([]), do: []

  defp sort_by_lineage(versions) do
    by_parent = Map.new(versions, fn version -> {parent_version_id(version), version} end)
    roots = Enum.filter(versions, &(parent_version_id(&1) == nil))

    case roots do
      [root] ->
        sorted = walk_chain(root, by_parent, [])
        if same_length?(sorted, versions), do: sorted, else: Enum.reverse(versions)

      _roots ->
        Enum.reverse(versions)
    end
  end

  defp same_length?([], []), do: true
  defp same_length?([_left | left], [_right | right]), do: same_length?(left, right)
  defp same_length?(_left, _right), do: false

  defp walk_chain(current, by_parent, acc) do
    acc = acc ++ [current]

    case version_id(current) do
      nil ->
        acc

      current_id ->
        case by_parent[current_id] do
          nil -> acc
          next -> walk_chain(next, by_parent, acc)
        end
    end
  end

  defp version_id(version), do: Map.get(version, :id) || Map.get(version, "id")

  defp parent_version_id(version),
    do: Map.get(version, :parent_version_id) || Map.get(version, "parent_version_id")
end
