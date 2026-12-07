# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.Hash do
  @moduledoc """
  Provides utility functions for hashing canonical payloads to ensure idempotency.

  The hash excludes event-specific metadata (like stripe_event_id) that would cause
  different events with the same business data to produce different hashes.
  """

  # Fields to exclude from hash - event metadata that doesn't affect business content
  @excluded_keys ["stripe_event_id", "stripe_event_type", "event_id", "event_type"]

  @spec compute_hash(term()) :: String.t()
  def compute_hash(payload) do
    payload
    |> exclude_event_metadata()
    |> normalize()
    |> :erlang.term_to_binary()
    |> hash()
    |> Base.encode16(case: :lower)
  end

  defp exclude_event_metadata(payload) when is_map(payload) do
    {metadata_entries, payload_entries} =
      Enum.split_with(payload, fn {key, _value} -> normalize_key(key) == "metadata" end)

    payload_entries
    |> Map.new()
    |> Map.put("metadata", sanitized_metadata(metadata_entries))
  end

  defp exclude_event_metadata(payload), do: payload

  defp sanitized_metadata([]), do: %{}

  defp sanitized_metadata([{_key, metadata} | _rest]) when is_map(metadata) do
    Map.reject(metadata, fn {meta_key, _value} -> normalize_key(meta_key) in @excluded_keys end)
  end

  defp sanitized_metadata([{_key, metadata} | _rest]), do: metadata

  defp normalize(%_{} = struct) do
    String.Chars.to_string(struct)
  rescue
    Protocol.UndefinedError -> inspect(struct)
  end

  defp normalize(value) when is_map(value) do
    value
    |> Enum.map(fn {k, v} -> {normalize_key(k), normalize(v)} end)
    |> Enum.sort_by(fn {k, _v} -> k end)
  end

  defp normalize(value) when is_list(value) do
    Enum.map(value, &normalize/1)
  end

  defp normalize(value), do: value

  defp normalize_key(key) do
    to_string(key)
  rescue
    Protocol.UndefinedError -> inspect(key)
  end

  defp hash(binary) when is_binary(binary) do
    :crypto.hash(:sha256, binary)
  end
end
