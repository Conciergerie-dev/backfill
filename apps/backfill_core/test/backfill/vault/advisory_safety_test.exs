# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vault.AdvisorySafetyTest do
  use ExUnit.Case, async: true

  alias Backfill.Encrypted.Binary, as: EncryptedBinary
  alias Backfill.Encrypted.CompressedMap
  alias Backfill.Vault
  alias Backfill.Vault.CipherConfig
  alias Cloak.Ciphers.AES.{CTR, GCM}
  alias Cloak.Ciphers.Deprecated.AES.CTR, as: LegacyCTR
  alias Cloak.Ecto.PBKDF2, as: EctoPBKDF2
  alias Cloak.Fields.PBKDF2, as: LegacyPBKDF2
  alias Cloak.InvalidConfig
  alias Cloak.MissingCipher
  alias Cloak.Tags.Decoder

  @repo_root Path.expand("../../../../..", __DIR__)

  test "the actual vault round-trips authenticated binary ciphertext" do
    plaintext = "synthetic credential" <> <<0, 255>>

    assert {:ok, ciphertext} = Vault.encrypt(plaintext)
    assert %{tag: "AES.GCM.V2"} = Decoder.decode(ciphertext)
    assert {:ok, ^plaintext} = Vault.decrypt(ciphertext)
    assert Vault.decrypt!(ciphertext) == plaintext
    assert {:ok, ^plaintext} = EncryptedBinary.load(ciphertext)
    assert {:ok, another_ciphertext} = Vault.encrypt(plaintext)
    refute another_ciphertext == ciphertext
  end

  test "modified IVs, authentication tags and ciphertext fail without returning plaintext" do
    {:ok, ciphertext} = Vault.encrypt("synthetic credential")
    %{remainder: remainder} = Decoder.decode(ciphertext)
    header_size = byte_size(ciphertext) - byte_size(remainder)

    for offset <- [header_size, header_size + 16, byte_size(ciphertext) - 1] do
      <<prefix::binary-size(offset), byte, suffix::binary>> = ciphertext
      tampered = prefix <> <<Bitwise.bxor(byte, 1)>> <> suffix

      assert {:error, %ArgumentError{message: "ciphertext authentication failed"}} =
               Vault.decrypt(tampered)

      assert_raise ArgumentError, "ciphertext authentication failed", fn ->
        Vault.decrypt!(tampered)
      end

      assert :error = EncryptedBinary.load(tampered)
      assert :error = CompressedMap.load(tampered)
    end
  end

  test "ciphertext encrypted with an unrelated key fails authentication" do
    [default: {GCM, options}] =
      CipherConfig.build!(Base.encode64(:crypto.strong_rand_bytes(32)))

    {:ok, ciphertext} = GCM.encrypt("synthetic credential", options)

    assert {:error, %ArgumentError{}} = Vault.decrypt(ciphertext)
    assert :error = EncryptedBinary.load(ciphertext)

    assert_raise ArgumentError, "ciphertext authentication failed", fn ->
      Vault.decrypt!(ciphertext)
    end
  end

  test "encrypted field types preserve nullable fields" do
    for type <- [EncryptedBinary, CompressedMap] do
      assert {:ok, nil} = type.dump(nil)
      assert {:ok, nil} = type.load(nil)
    end

    payload = %{"credential" => "synthetic"}
    assert {:ok, ciphertext} = CompressedMap.dump(payload)
    assert {:ok, ^payload} = CompressedMap.load(ciphertext)
  end

  test "vault initialization preserves authenticated cipher configuration and fallback labels" do
    options = [tag: "AES.GCM.V2", key: :crypto.strong_rand_bytes(32)]

    config = [
      json_library: Jason,
      ciphers: [default: {GCM, options}, previous: {GCM, Keyword.put(options, :tag, "prior")}]
    ]

    assert {:ok, ^config} = Vault.init(config)
  end

  test "vault startup refuses modern and deprecated CTR, including fallback decryptors" do
    options = [tag: "AES.GCM.V2", key: :crypto.strong_rand_bytes(32)]

    for cipher <- [CTR, LegacyCTR],
        ciphers <- [
          [default: {cipher, options}],
          [default: {GCM, options}, legacy: {cipher, options}]
        ] do
      assert {:error, %InvalidConfig{}} = GenServer.start(Vault, ciphers: ciphers)
    end
  end

  test "vault startup refuses missing, empty or malformed cipher configuration" do
    for config <- [[], [ciphers: []], [ciphers: nil], [ciphers: :invalid], [ciphers: [:invalid]]] do
      assert {:error, %InvalidConfig{}} = GenServer.start(Vault, config)
    end
  end

  test "the actual vault does not decrypt CTR ciphertext" do
    {:ok, ciphertext} =
      CTR.encrypt("synthetic credential",
        tag: "AES.CTR.V1",
        key: :crypto.strong_rand_bytes(32)
      )

    assert {:error, %MissingCipher{}} = Vault.decrypt(ciphertext)
    assert :error = EncryptedBinary.load(ciphertext)
  end

  test "the optional vulnerable PBKDF2 dependency and field module are unavailable" do
    assert {:error, :bad_name} = :code.lib_dir(:pbkdf2)
    refute Code.ensure_loaded?(:pbkdf2)
    refute Code.ensure_loaded?(EctoPBKDF2)
    refute Code.ensure_loaded?(LegacyPBKDF2)
  end

  test "production code does not introduce PBKDF2 fields or the optional Erlang dependency" do
    sources =
      ["apps/*/lib/**/*.{ex,exs}", "config/**/*.exs", "ops/**/*.exs"]
      |> Enum.flat_map(&Path.wildcard(Path.join(@repo_root, &1)))

    assert sources != []

    for path <- sources do
      {_, references_pbkdf2?} =
        path
        |> File.read!()
        |> Code.string_to_quoted!(file: path)
        |> Macro.prewalk(false, fn
          {:__aliases__, _, segments} = node, found ->
            {node, found or :PBKDF2 in segments}

          node, _found when node in [:pbkdf2, EctoPBKDF2, LegacyPBKDF2] ->
            {node, true}

          node, found ->
            {node, found}
        end)

      refute references_pbkdf2?,
             "Review EEF-CVE-2026-94206 exemption before adding PBKDF2 in #{Path.relative_to(path, @repo_root)}"
    end
  end
end
