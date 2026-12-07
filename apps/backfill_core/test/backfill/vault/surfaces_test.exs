# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Vault.SurfacesTest do
  use Backfill.DataCase, async: false

  alias Backfill.Test.MaintenanceRepo
  alias Backfill.Vault.Surfaces

  test "the deployed bytea schema is fully classified and tenant surfaces force RLS" do
    assert :ok = Surfaces.validate_schema!(Repo)

    assert Enum.map(Surfaces.all(), & &1.name) == [
             "users.totp_secret",
             "tenants.encrypted_tax_id",
             "tenant_secrets.encrypted_value",
             "source_payloads.encrypted_payload",
             "outbound_webhook_endpoints.secret",
             "vault_key_isolation_canaries.ciphertext"
           ]
  end

  @tag maintenance_sandbox: :app
  test "schema validation rejects nullable drift on a required ciphertext" do
    with_maintenance_role(fn ->
      MaintenanceRepo.query!(
        "ALTER TABLE source_payloads ALTER COLUMN encrypted_payload DROP NOT NULL",
        []
      )
    end)

    assert_raise RuntimeError, ~r/nullability differs/, fn ->
      Surfaces.validate_schema!(MaintenanceRepo)
    end
  end
end
