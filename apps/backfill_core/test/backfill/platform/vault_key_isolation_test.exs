# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.VaultKeyIsolationTest do
  use Backfill.DataCase, async: false

  alias Backfill.Platform.VaultKeyIsolation
  alias Backfill.Repo
  alias Backfill.Test.RuntimeConfiguredVault
  alias Ecto.Adapters.SQL

  setup do
    {:ok, ciphertext} = Backfill.Vault.encrypt(VaultKeyIsolation.sentinel_plaintext())

    SQL.query!(
      Repo,
      """
      INSERT INTO vault_key_isolation_canaries (id, ciphertext, ciphertext_sha256)
      VALUES (1, $1, $2)
      ON CONFLICT (id) DO UPDATE
      SET ciphertext = EXCLUDED.ciphertext,
          ciphertext_sha256 = EXCLUDED.ciphertext_sha256
      """,
      [ciphertext, :crypto.hash(:sha256, ciphertext)]
    )

    on_exit(fn -> Application.delete_env(:backfill_core, RuntimeConfiguredVault) end)
    :ok
  end

  test "production accepts its sentinel" do
    assert :ok = VaultKeyIsolation.verify(Repo)
  end

  test "the standard production application supervises the canary" do
    original_environment = Application.get_env(:backfill_core, :environment)

    on_exit(fn ->
      Application.put_env(:backfill_core, :environment, original_environment)
    end)

    Application.put_env(:backfill_core, :environment, :prod)

    assert VaultKeyIsolation in Backfill.Application.child_specs()
  end

  test "standard production rejects an unrelated Vault key" do
    Application.put_env(:backfill_core, RuntimeConfiguredVault,
      ciphers: [
        default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V2", key: :crypto.strong_rand_bytes(32)}
      ]
    )

    start_supervised!(RuntimeConfiguredVault)

    assert {:error, :production_key_rejected} =
             VaultKeyIsolation.verify(Repo,
               decrypt: &RuntimeConfiguredVault.decrypt/1
             )
  end

  test "an unrelated key fails the canary" do
    unrelated_key = :crypto.strong_rand_bytes(32)

    Application.put_env(:backfill_core, RuntimeConfiguredVault,
      ciphers: [
        default: {Cloak.Ciphers.AES.GCM, tag: "AES.GCM.V1", key: unrelated_key}
      ]
    )

    start_supervised!(RuntimeConfiguredVault)

    assert {:error, :production_key_rejected} =
             VaultKeyIsolation.verify(Repo, decrypt: &RuntimeConfiguredVault.decrypt/1)
  end

  test "missing or modified production canary fails closed before decrypt" do
    SQL.query!(Repo, "UPDATE vault_key_isolation_canaries SET ciphertext_sha256 = $1", [
      :crypto.strong_rand_bytes(32)
    ])

    assert {:error, :canary_digest_mismatch} = VaultKeyIsolation.verify(Repo)

    SQL.query!(Repo, "DELETE FROM vault_key_isolation_canaries", [])
    assert {:error, :canary_missing} = VaultKeyIsolation.verify(Repo)
  end
end
