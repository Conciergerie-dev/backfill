# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.VaultKeyIsolation do
  @moduledoc """
  Boot barrier proving that the configured Vault key can decrypt the production canary.

  The singleton canary detects missing or incorrect Vault configuration before
  encrypted application data is read.
  """

  alias Backfill.Repo
  alias Ecto.Adapters.SQL

  @canary_id 1
  @sentinel_plaintext "backfill:vault-key-isolation:v1"

  def child_spec(opts) do
    %{
      id: __MODULE__,
      start: {__MODULE__, :start_link, [opts]},
      restart: :temporary
    }
  end

  def start_link(_opts) do
    case verify(Repo) do
      :ok -> :ignore
      {:error, reason} -> {:error, {:vault_key_isolation_failed, reason}}
    end
  end

  @doc "Verifies the production canary against the deployment's active Vault."
  @spec verify(module(), keyword()) :: :ok | {:error, term()}
  def verify(repo \\ Repo, opts \\ []) do
    decrypt = Keyword.get(opts, :decrypt, &Backfill.Vault.decrypt/1)

    with {:ok, ciphertext} <- load_canary(repo),
         result <- decrypt.(ciphertext) do
      verify_decryption(result)
    end
  rescue
    error -> {:error, {:canary_query_failed, Exception.message(error)}}
  end

  @doc false
  def sentinel_plaintext, do: @sentinel_plaintext

  defp load_canary(repo) do
    case SQL.query!(
           repo,
           """
           SELECT ciphertext, ciphertext_sha256
           FROM vault_key_isolation_canaries
           WHERE id = $1
           """,
           [@canary_id]
         ).rows do
      [[ciphertext, expected_hash]] when is_binary(ciphertext) and is_binary(expected_hash) ->
        if :crypto.hash(:sha256, ciphertext) == expected_hash do
          {:ok, ciphertext}
        else
          {:error, :canary_digest_mismatch}
        end

      [] ->
        {:error, :canary_missing}

      _rows ->
        {:error, :canary_invalid}
    end
  end

  defp verify_decryption({:ok, @sentinel_plaintext}), do: :ok
  defp verify_decryption({:ok, :error}), do: {:error, :production_key_rejected}
  defp verify_decryption({:ok, _other}), do: {:error, :canary_plaintext_mismatch}
  defp verify_decryption({:error, _reason}), do: {:error, :production_key_rejected}
  defp verify_decryption(:error), do: {:error, :production_key_rejected}
end
