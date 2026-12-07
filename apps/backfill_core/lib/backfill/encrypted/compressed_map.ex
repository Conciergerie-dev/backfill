# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Encrypted.CompressedMap do
  @moduledoc """
  Custom Ecto type for encrypted and optionally compressed map/JSON fields.

  Uses Backfill.Vault for envelope encryption. Compresses payloads larger than
  4KB with gzip before encryption to reduce storage overhead.

  ## Storage Format

  The stored binary has a 1-byte header indicating compression:
  - `<<0>>` + encrypted_json: Uncompressed payload
  - `<<1>>` + encrypted_gzip: Gzip-compressed payload

  ## Usage

  ```elixir
  field :encrypted_payload, Backfill.Encrypted.CompressedMap
  ```
  """

  use Ecto.Type

  @compression_threshold 4096

  @impl Ecto.Type
  def type, do: :binary

  @impl Ecto.Type
  def cast(value) when is_map(value), do: {:ok, value}

  def cast(value) when is_binary(value) do
    case Jason.decode(value) do
      {:ok, map} -> {:ok, map}
      _ -> :error
    end
  end

  def cast(_), do: :error

  @impl Ecto.Type
  def dump(nil), do: {:ok, nil}

  def dump(value) when is_map(value) do
    json = Jason.encode!(value)

    {header, payload} =
      if byte_size(json) >= @compression_threshold do
        {<<1>>, :zlib.gzip(json)}
      else
        {<<0>>, json}
      end

    case Backfill.Vault.encrypt(header <> payload) do
      {:ok, encrypted} -> {:ok, encrypted}
      _ -> :error
    end
  end

  def dump(_), do: :error

  @impl Ecto.Type
  def load(nil), do: {:ok, nil}

  def load(encrypted) when is_binary(encrypted) do
    case Backfill.Vault.decrypt(encrypted) do
      {:ok, <<0, json::binary>>} ->
        Jason.decode(json)

      {:ok, <<1, compressed::binary>>} ->
        json = :zlib.gunzip(compressed)
        Jason.decode(json)

      {:ok, data} ->
        # Legacy format without header - treat as uncompressed JSON
        Jason.decode(data)

      _ ->
        :error
    end
  end

  def load(_), do: :error

  @impl Ecto.Type
  def equal?(a, b), do: a == b

  @impl Ecto.Type
  def embed_as(_), do: :dump
end
