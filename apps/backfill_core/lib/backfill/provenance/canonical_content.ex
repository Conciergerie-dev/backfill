# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.CanonicalContent do
  @moduledoc """
  Versioned content hashing for canonical business state.

  The hash deliberately excludes only the host-owned provenance presentation
  envelope at `metadata.backfill.provenance`. All other metadata remains in the
  content domain because posting policies and extensions may consume it.
  """

  alias Backfill.LedgerCI.CanonicalJSON

  @version 1
  @reserved_atom_keys %{
    "metadata" => :metadata,
    "backfill" => :backfill,
    "provenance" => :provenance
  }

  @doc "The active canonical-content hash codec version."
  @spec version() :: pos_integer()
  def version, do: @version

  @doc "Returns the lowercase SHA-256 digest for typed canonical business content."
  @spec hash(String.t(), term()) :: String.t()
  def hash(document_type, payload) when is_binary(document_type) and document_type != "" do
    CanonicalJSON.sha256(%{
      "codec" => "canonical-content-v#{@version}",
      "document_type" => document_type,
      "payload" => strip_server_origin(payload)
    })
  end

  @doc "Removes only the reserved host-owned provenance presentation envelope."
  @spec strip_server_origin(term()) :: term()
  def strip_server_origin(payload) when is_map(payload) do
    case fetch_key(payload, "metadata") do
      :error ->
        payload

      {:ok, metadata_key, metadata} when is_map(metadata) ->
        stripped_metadata = strip_backfill_provenance(metadata)

        if map_size(stripped_metadata) == 0 do
          Map.delete(payload, metadata_key)
        else
          Map.put(payload, metadata_key, stripped_metadata)
        end

      {:ok, _metadata_key, _metadata} ->
        payload
    end
  end

  def strip_server_origin(payload), do: payload

  defp strip_backfill_provenance(metadata) do
    case fetch_key(metadata, "backfill") do
      :error ->
        metadata

      {:ok, backfill_key, backfill} when is_map(backfill) ->
        stripped_backfill = delete_key(backfill, "provenance")

        if map_size(stripped_backfill) == 0 do
          Map.delete(metadata, backfill_key)
        else
          Map.put(metadata, backfill_key, stripped_backfill)
        end

      {:ok, _backfill_key, _backfill} ->
        metadata
    end
  end

  defp fetch_key(map, key) do
    string_value = Map.fetch(map, key)
    atom_key = Map.fetch!(@reserved_atom_keys, key)
    atom_value = Map.fetch(map, atom_key)

    case {string_value, atom_value} do
      {{:ok, _value}, {:ok, _other}} ->
        raise ArgumentError,
              "canonical payload contains both string and atom forms of #{inspect(key)}"

      {{:ok, value}, :error} ->
        {:ok, key, value}

      {:error, {:ok, value}} ->
        {:ok, atom_key, value}

      {:error, :error} ->
        :error
    end
  end

  defp delete_key(map, key) do
    atom_key = Map.fetch!(@reserved_atom_keys, key)

    if Map.has_key?(map, key) and Map.has_key?(map, atom_key) do
      raise ArgumentError,
            "canonical payload contains both string and atom forms of #{inspect(key)}"
    end

    map
    |> Map.delete(key)
    |> Map.delete(atom_key)
  end
end
