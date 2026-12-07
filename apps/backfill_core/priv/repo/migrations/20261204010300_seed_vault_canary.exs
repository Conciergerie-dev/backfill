# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.SeedVaultCanary do
  use Ecto.Migration

  alias Backfill.Platform.VaultKeyIsolation

  @moduledoc "Seeds the installation canary with the configured Vault key."

  def up do
    vault_started? = ensure_vault_started!()

    try do
      {:ok, ciphertext} = Backfill.Vault.encrypt(VaultKeyIsolation.sentinel_plaintext())

      repo().query!(
        """
        INSERT INTO vault_key_isolation_canaries (id, ciphertext, ciphertext_sha256)
        VALUES (1, $1, $2)
        ON CONFLICT (id) DO NOTHING
        """,
        [ciphertext, :crypto.hash(:sha256, ciphertext)]
      )
    after
      stop_started_vault(vault_started?)
    end
  end

  defp ensure_vault_started! do
    case Process.whereis(Backfill.Vault) do
      nil ->
        case Backfill.Vault.start_link() do
          {:ok, _pid} -> true
          {:error, {:already_started, _pid}} -> false
        end

      _pid ->
        false
    end
  end

  defp stop_started_vault(true), do: GenServer.stop(Backfill.Vault)
  defp stop_started_vault(false), do: :ok
end
