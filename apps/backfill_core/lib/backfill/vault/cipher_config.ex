# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vault.CipherConfig do
  @moduledoc "Configures credential encryption from the instance's persistent key."

  @spec build!(String.t()) :: keyword()
  def build!(encoded) do
    [default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V2", key: decode_key!(encoded)}]
  end

  @spec decode_key!(String.t()) :: binary()
  def decode_key!(encoded) when is_binary(encoded) do
    case Base.decode64(String.trim(encoded)) do
      {:ok, key} when byte_size(key) == 32 ->
        key

      _ ->
        raise "CREDENTIALS_KEY must be a valid Base64-encoded 32-byte value"
    end
  end

  def decode_key!(_), do: raise("CREDENTIALS_KEY must be a valid Base64-encoded 32-byte value")
end
