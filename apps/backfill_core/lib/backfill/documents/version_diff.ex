# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.VersionDiff do
  @moduledoc """
  Pure, deterministic diff computation between canonical version payloads.

  Computes coarse-grained summaries for storage and detailed diffs for UI display.
  Uses three-tier line matching to handle both stable IDs (Stripe) and indexed refs (QuickBooks).

  ## Line Matching Strategy

  1. **Tier 1 - Exact line_ref match**: Primary for stable connectors
  2. **Tier 2 - Content signature**: `line_type:sku:amount:description` for unstable refs
  3. **Tier 3 - Position fallback**: Last resort when no other match

  ## Schema Version

  The summary format includes a version key (`"v" => 1`) for safe future evolution.
  """

  import Backfill.Resources.CanonicalUtils, only: [to_decimal: 1]

  @schema_version 1

  # Header fields to compare (exclude computed/meta fields)
  @header_fields ~w(
    status currency total_amount subtotal tax_amount discount_amount
    fee_amount shipping_amount net_amount customer_id issued_at due_at
    paid_at voided_at invoice_number document_number source_system source_id
  )

  # Line fields to compare
  @line_fields ~w(amount quantity unit_amount description sku line_type metadata)

  @doc """
  Quick check if two payloads have any differences.
  """
  @spec changed?(map() | nil, map() | nil) :: boolean()
  def changed?(nil, nil), do: false
  def changed?(nil, _new), do: true
  def changed?(_old, nil), do: true

  def changed?(old_payload, new_payload) when is_map(old_payload) and is_map(new_payload) do
    # Quick hash-based check first
    old_normalized = normalize_for_comparison(old_payload)
    new_normalized = normalize_for_comparison(new_payload)
    old_normalized != new_normalized
  end

  @doc """
  Compute coarse summary for storage in :changes attribute.

  Returns a map with schema version, counts, changed fields, and financial delta.
  Empty map `%{}` for initial versions (no parent).
  """
  @spec compute_summary(map() | nil, map() | nil, keyword()) :: map()
  def compute_summary(old_payload, new_payload, _opts \\ [])

  def compute_summary(nil, _new_payload, _opts), do: %{}
  def compute_summary(_old_payload, nil, _opts), do: %{}

  def compute_summary(old_payload, new_payload, _opts)
      when is_map(old_payload) and is_map(new_payload) do
    header_changes = compute_header_changes(old_payload, new_payload)
    field_details = compute_field_details(old_payload, new_payload)
    line_changes = compute_line_changes(old_payload, new_payload)

    total_delta = compute_total_delta(old_payload, new_payload)
    currency = new_payload["currency"] || old_payload["currency"]

    %{
      "v" => @schema_version,
      "total_delta" => format_decimal(total_delta),
      "currency" => currency,
      "counts" => %{
        "fields" => length(header_changes),
        "lines_added" => length(line_changes.added),
        "lines_removed" => length(line_changes.removed),
        "lines_modified" => length(line_changes.modified)
      },
      "changed_fields" => header_changes |> Enum.take(10),
      "field_changes" => field_details |> Enum.take(5) |> Enum.map(&stringify_field_change/1)
    }
  end

  defp stringify_field_change(%{field: field, type: type, old: old, new: new}) do
    %{"field" => to_string(field), "type" => type, "old" => old, "new" => new}
  end

  @doc """
  Compute detailed diff for UI display.

  Returns field-level and line-level changes suitable for rendering comparison views.
  """
  @spec compute_detail(map() | nil, map() | nil, keyword()) :: map()
  def compute_detail(old_payload, new_payload, _opts \\ [])

  def compute_detail(nil, new_payload, _opts) when is_map(new_payload) do
    lines = get_lines(new_payload)

    %{
      fields: [],
      lines: %{
        added: Enum.map(lines, &line_summary/1),
        removed: [],
        modified: []
      }
    }
  end

  def compute_detail(old_payload, nil, _opts) when is_map(old_payload) do
    lines = get_lines(old_payload)

    %{
      fields: [],
      lines: %{
        added: [],
        removed: Enum.map(lines, &line_summary/1),
        modified: []
      }
    }
  end

  def compute_detail(old_payload, new_payload, _opts)
      when is_map(old_payload) and is_map(new_payload) do
    field_changes = compute_field_details(old_payload, new_payload)
    line_changes = compute_line_changes(old_payload, new_payload)

    %{
      fields: field_changes,
      lines: %{
        added: Enum.map(line_changes.added, &line_summary/1),
        removed: Enum.map(line_changes.removed, &line_summary/1),
        modified:
          Enum.map(line_changes.modified, fn {old_line, new_line} ->
            %{
              line_ref: new_line["line_ref"] || old_line["line_ref"],
              line_number: new_line["line_number"] || old_line["line_number"],
              changes: compute_line_field_changes(old_line, new_line)
            }
          end)
      }
    }
  end

  def compute_detail(_, _, _), do: %{fields: [], lines: %{added: [], removed: [], modified: []}}

  # ============================================================================
  # Header Comparison
  # ============================================================================

  defp compute_header_changes(old_payload, new_payload) do
    @header_fields
    |> Enum.filter(fn field ->
      old_val = normalize_value(old_payload[field])
      new_val = normalize_value(new_payload[field])
      not values_equal?(old_val, new_val)
    end)
  end

  defp compute_field_details(old_payload, new_payload) do
    @header_fields
    |> Enum.reduce([], fn field, acc ->
      old_val = old_payload[field]
      new_val = new_payload[field]
      old_normalized = normalize_value(old_val)
      new_normalized = normalize_value(new_val)

      cond do
        values_equal?(old_normalized, new_normalized) ->
          acc

        is_nil(old_normalized) and not is_nil(new_normalized) ->
          [%{field: field, type: "added", old: nil, new: format_value(new_val)} | acc]

        not is_nil(old_normalized) and is_nil(new_normalized) ->
          [%{field: field, type: "removed", old: format_value(old_val), new: nil} | acc]

        true ->
          [
            %{
              field: field,
              type: "modified",
              old: format_value(old_val),
              new: format_value(new_val)
            }
            | acc
          ]
      end
    end)
    |> Enum.reverse()
  end

  # ============================================================================
  # Line Matching and Comparison
  # ============================================================================

  defp compute_line_changes(old_payload, new_payload) do
    old_lines = get_lines(old_payload) |> Enum.with_index()
    new_lines = get_lines(new_payload) |> Enum.with_index()

    # Build indexes for matching
    new_by_ref = index_by_ref(new_lines)
    new_by_sig = index_by_signature(new_lines)

    # Track which new lines have been matched
    {matched, unmatched_old, used_new_indices} =
      match_old_lines(old_lines, new_by_ref, new_by_sig, new_lines)

    # Any new lines not matched are additions
    added =
      new_lines
      |> Enum.reject(fn {_line, idx} -> MapSet.member?(used_new_indices, idx) end)
      |> Enum.map(fn {line, _idx} -> line end)

    # Categorize matched pairs
    {modified, _unchanged} =
      Enum.split_with(matched, fn {old_line, new_line} ->
        line_modified?(old_line, new_line)
      end)

    %{
      added: added,
      removed: unmatched_old,
      modified: modified
    }
  end

  defp match_old_lines(old_lines, new_by_ref, new_by_sig, new_lines) do
    Enum.reduce(old_lines, {[], [], MapSet.new()}, fn {old_line, old_idx},
                                                      {matched, unmatched, used} ->
      case find_match(old_line, old_idx, new_by_ref, new_by_sig, new_lines, used) do
        {:matched, new_line, new_idx} ->
          {[{old_line, new_line} | matched], unmatched, MapSet.put(used, new_idx)}

        :no_match ->
          {matched, [old_line | unmatched], used}
      end
    end)
  end

  defp find_match(old_line, old_idx, new_by_ref, new_by_sig, new_lines, used) do
    # Tier 1: Exact line_ref match (only if content is similar)
    line_ref = old_line["line_ref"]

    case line_ref && Map.get(new_by_ref, line_ref) do
      {new_line, new_idx} when not is_nil(new_line) ->
        cond do
          MapSet.member?(used, new_idx) ->
            # Already used, try signature
            try_signature_match(old_line, new_by_sig, new_lines, old_idx, used)

          content_similar?(old_line, new_line) ->
            # line_ref matches AND content is similar - accept the match
            {:matched, new_line, new_idx}

          true ->
            # line_ref matches but content is completely different (QuickBooks shift scenario)
            # Skip line_ref match and try signature matching instead
            try_signature_match(old_line, new_by_sig, new_lines, old_idx, used)
        end

      _ ->
        try_signature_match(old_line, new_by_sig, new_lines, old_idx, used)
    end
  end

  # Check if two lines have similar content (same line_type and either same sku or same description)
  defp content_similar?(old_line, new_line) do
    old_type = normalize_string(old_line["line_type"]) || "line_item"
    new_type = normalize_string(new_line["line_type"]) || "line_item"

    old_type == new_type and
      content_identifiers_match?(
        normalize_string(old_line["sku"]),
        normalize_string(new_line["sku"]),
        normalize_string(old_line["description"]),
        normalize_string(new_line["description"])
      )
  end

  # Consider similar if: same SKU, or same description (first 30 chars), or both nil
  defp content_identifiers_match?(old_sku, new_sku, _old_desc, _new_desc)
       when old_sku != nil and old_sku == new_sku,
       do: true

  defp content_identifiers_match?(_old_sku, _new_sku, old_desc, new_desc)
       when old_desc != nil and new_desc != nil,
       do: String.slice(old_desc, 0, 30) == String.slice(new_desc, 0, 30)

  defp content_identifiers_match?(nil, nil, nil, nil), do: true
  defp content_identifiers_match?(_old_sku, _new_sku, _old_desc, _new_desc), do: false

  defp try_signature_match(old_line, new_by_sig, new_lines, old_idx, used) do
    # Tier 2: Content signature match
    sig = compute_signature(old_line)

    case find_unused_candidate(Map.get(new_by_sig, sig), used) do
      {:found, new_line, new_idx} -> {:matched, new_line, new_idx}
      :not_found -> try_position_match(old_idx, new_lines, used)
    end
  end

  defp find_unused_candidate(candidates, used) when is_list(candidates) and candidates != [] do
    case Enum.find(candidates, fn {_line, idx} -> not MapSet.member?(used, idx) end) do
      {new_line, new_idx} -> {:found, new_line, new_idx}
      nil -> :not_found
    end
  end

  defp find_unused_candidate(_candidates, _used), do: :not_found

  defp try_position_match(old_idx, new_lines, used) do
    # Tier 3: Position fallback
    case Enum.at(new_lines, old_idx) do
      {new_line, new_idx} when not is_nil(new_line) ->
        if MapSet.member?(used, new_idx) do
          :no_match
        else
          {:matched, new_line, new_idx}
        end

      _ ->
        :no_match
    end
  end

  defp index_by_ref(lines_with_index) do
    lines_with_index
    |> Enum.reduce(%{}, fn {line, idx}, acc ->
      case line["line_ref"] do
        nil -> acc
        "" -> acc
        ref -> Map.put(acc, ref, {line, idx})
      end
    end)
  end

  defp index_by_signature(lines_with_index) do
    lines_with_index
    |> Enum.reduce(%{}, fn {line, idx}, acc ->
      sig = compute_signature(line)
      Map.update(acc, sig, [{line, idx}], fn existing -> [{line, idx} | existing] end)
    end)
  end

  @doc """
  Compute content signature for line matching.

  Normalizes: downcase SKU, trim description, normalize amounts.
  """
  def compute_signature(line) do
    line_type = normalize_string(line["line_type"]) || "line_item"
    sku = normalize_string(line["sku"]) || ""
    amount = normalize_amount(line["amount"])
    description = normalize_string(line["description"]) || ""

    # Take first 50 chars of description for signature
    desc_prefix = String.slice(description, 0, 50)

    "#{line_type}:#{sku}:#{amount}:#{desc_prefix}"
  end

  defp line_modified?(old_line, new_line) do
    @line_fields
    |> Enum.any?(fn field ->
      old_val = normalize_value(old_line[field])
      new_val = normalize_value(new_line[field])
      not values_equal?(old_val, new_val)
    end)
  end

  defp compute_line_field_changes(old_line, new_line) do
    @line_fields
    |> Enum.reduce([], fn field, acc ->
      old_val = old_line[field]
      new_val = new_line[field]
      old_normalized = normalize_value(old_val)
      new_normalized = normalize_value(new_val)

      if values_equal?(old_normalized, new_normalized) do
        acc
      else
        [%{field: field, from: format_value(old_val), to: format_value(new_val)} | acc]
      end
    end)
    |> Enum.reverse()
  end

  # ============================================================================
  # Value Normalization and Comparison
  # ============================================================================

  defp normalize_for_comparison(payload) do
    # Strip metadata and computed fields for comparison
    payload
    |> Map.drop(["metadata", "source_metadata", "recorded_at", "payload_hash"])
    |> normalize_map_deeply()
  end

  defp normalize_map_deeply(value) when is_map(value) do
    value
    |> Enum.map(fn {k, v} -> {k, normalize_map_deeply(v)} end)
    |> Enum.sort_by(fn {k, _} -> k end)
    |> Map.new()
  end

  defp normalize_map_deeply(value) when is_list(value) do
    Enum.map(value, &normalize_map_deeply/1)
  end

  defp normalize_map_deeply(value), do: normalize_value(value)

  defp normalize_value(nil), do: nil
  defp normalize_value(""), do: nil
  defp normalize_value(%Decimal{} = d), do: Decimal.normalize(d)

  defp normalize_value(value) when is_binary(value) do
    case to_decimal(value) do
      %Decimal{} = d -> Decimal.normalize(d)
      nil -> String.trim(value)
    end
  end

  defp normalize_value(value) when is_number(value) do
    to_decimal(value) |> Decimal.normalize()
  end

  defp normalize_value(value), do: value

  defp normalize_string(nil), do: nil
  defp normalize_string(""), do: nil

  defp normalize_string(s) when is_binary(s) do
    s |> String.trim() |> String.downcase()
  end

  defp normalize_string(_), do: nil

  defp normalize_amount(nil), do: "0"
  defp normalize_amount(""), do: "0"

  defp normalize_amount(value) do
    case to_decimal(value) do
      %Decimal{} = d -> Decimal.to_string(Decimal.normalize(d))
      nil -> "0"
    end
  end

  defp values_equal?(nil, nil), do: true
  defp values_equal?(nil, _), do: false
  defp values_equal?(_, nil), do: false

  defp values_equal?(%Decimal{} = a, %Decimal{} = b) do
    Decimal.equal?(a, b)
  end

  defp values_equal?(a, b), do: a == b

  # ============================================================================
  # Helpers
  # ============================================================================

  defp get_lines(payload) do
    case payload["lines"] do
      lines when is_list(lines) -> lines
      _ -> []
    end
  end

  defp compute_total_delta(old_payload, new_payload) do
    old_total = to_decimal(old_payload["total_amount"]) || Decimal.new(0)
    new_total = to_decimal(new_payload["total_amount"]) || Decimal.new(0)
    Decimal.sub(new_total, old_total)
  end

  defp format_decimal(%Decimal{} = d) do
    # Use :normal format to avoid scientific notation
    d |> Decimal.normalize() |> Decimal.to_string(:normal)
  end

  defp format_decimal(nil), do: "0"

  defp format_value(%Decimal{} = d), do: Decimal.to_string(d)
  defp format_value(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp format_value(%Date{} = d), do: Date.to_iso8601(d)
  defp format_value(value), do: value

  defp line_summary(line) do
    %{
      line_ref: line["line_ref"],
      line_number: line["line_number"],
      line_type: line["line_type"],
      description: line["description"],
      sku: line["sku"],
      amount: format_value(line["amount"])
    }
  end
end
