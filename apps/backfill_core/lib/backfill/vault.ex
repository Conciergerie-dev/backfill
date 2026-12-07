# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vault do
  @moduledoc """
  Cloak vault for encrypting sensitive data (secrets, API keys, credentials).

  Configured with envelope encryption using a master key from environment variables.
  """
  use Cloak.Vault, otp_app: :backfill_core

  alias Cloak.Ciphers.AES.GCM

  @impl GenServer
  def init(config), do: init_ciphers(config, Keyword.get(config, :ciphers, []))

  if Application.compile_env(:backfill_core, :environment) == :test do
    alias Backfill.Vault.CipherConfig

    defp init_ciphers(config, :derive_test_key) do
      seed = CipherConfig.decode_key!(System.get_env("CREDENTIALS_KEY"))
      # Separate test ciphertext from development while keeping one key across test processes.
      key = :crypto.mac(:hmac, :sha256, seed, "backfill/test-vault/v1")
      init(Keyword.put(config, :ciphers, default: {GCM, tag: "AES.GCM.V2", key: key}))
    end
  end

  defp init_ciphers(config, ciphers) do
    if is_list(ciphers) and ciphers != [] and
         Enum.all?(ciphers, fn
           {label, {GCM, options}} when is_atom(label) and is_list(options) -> true
           _ -> false
         end) do
      {:ok, config}
    else
      {:stop,
       Cloak.InvalidConfig.exception(
         "Backfill.Vault requires authenticated AES.GCM ciphers for every label"
       )}
    end
  end

  @impl Cloak.Vault
  def decrypt(ciphertext) do
    case super(ciphertext) do
      {:ok, plaintext} when is_binary(plaintext) ->
        {:ok, plaintext}

      # Cloak 1.1.4 wraps an OTP authentication failure as {:ok, :error}.
      {:ok, _invalid_plaintext} ->
        {:error, ArgumentError.exception("ciphertext authentication failed")}

      error ->
        error
    end
  end

  @impl Cloak.Vault
  def decrypt!(ciphertext) do
    case decrypt(ciphertext) do
      {:ok, plaintext} -> plaintext
      {:error, error} -> raise error
    end
  end
end
