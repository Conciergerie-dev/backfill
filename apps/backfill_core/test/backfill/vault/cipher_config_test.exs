# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vault.CipherConfigTest do
  use ExUnit.Case, async: true

  alias Backfill.Vault.CipherConfig
  alias Cloak.Ciphers.AES.GCM

  test "uses the supplied persistent key for the supported ciphertext format" do
    key = :crypto.strong_rand_bytes(32)
    assert [default: {GCM, options}] = CipherConfig.build!(Base.encode64(key))
    assert {:ok, ciphertext} = GCM.encrypt("credential", options)
    assert {:ok, "credential"} = GCM.decrypt(ciphertext, tag: "AES.GCM.V2", key: key)
    refute GCM.can_decrypt?(ciphertext, tag: "AES.GCM.V1", key: key)
  end

  test "rejects missing and malformed keys" do
    for key <- [nil, "", "not base64", Base.encode64("short")] do
      assert_raise RuntimeError, ~r/CREDENTIALS_KEY/, fn -> CipherConfig.build!(key) end
    end
  end
end
