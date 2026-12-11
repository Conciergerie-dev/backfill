# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.InstallationTest do
  use Backfill.DataCase, async: false

  alias Backfill.Platform.VaultKeyIsolation
  alias Backfill.Release.Installation
  alias Backfill.Test.MaintenanceRepo

  setup do
    {:ok, ciphertext} = Backfill.Vault.encrypt(VaultKeyIsolation.sentinel_plaintext())

    Repo.query!(
      """
      INSERT INTO vault_key_isolation_canaries (id, ciphertext, ciphertext_sha256)
      VALUES (1, $1, $2) ON CONFLICT (id) DO UPDATE
      SET ciphertext = EXCLUDED.ciphertext, ciphertext_sha256 = EXCLUDED.ciphertext_sha256
      """,
      [ciphertext, :crypto.hash(:sha256, ciphertext)]
    )

    :ok
  end

  @tag maintenance_sandbox: :app
  test "initialization can be repeated without changing the encryption key check" do
    before = Repo.query!("SELECT ciphertext FROM vault_key_isolation_canaries", []).rows
    assert :ok = with_maintenance_role(fn -> Installation.initialize!(MaintenanceRepo) end)
    assert :ok = with_maintenance_role(fn -> Installation.initialize!(MaintenanceRepo) end)

    assert Repo.query!("SELECT ciphertext FROM vault_key_isolation_canaries", []).rows ==
             before
  end

  @tag maintenance_sandbox: :app
  test "verifies an existing installation without requiring transition records" do
    user = Backfill.AccountsFixtures.user_fixture()
    assert :ok = with_maintenance_role(fn -> Installation.initialize!(MaintenanceRepo) end)
    assert Backfill.Accounts.get_user_by_email(user.email).id == user.id
  end

  @tag maintenance_sandbox: :app
  test "rejects unreadable stored credentials instead of replacing them" do
    user = Backfill.AccountsFixtures.user_fixture()

    Repo.query!("UPDATE users SET totp_secret = $1 WHERE id = $2", [
      <<1, 2, 3>>,
      Ecto.UUID.dump!(user.id)
    ])

    assert_raise RuntimeError, ~r/Recovery decryption failed on users.totp_secret/, fn ->
      with_maintenance_role(fn -> Installation.initialize!(MaintenanceRepo) end)
    end
  end

  test "rejects missing and newer migration versions" do
    assert :ok = Installation.verify_schema!(Repo)

    Repo.query!(
      "DELETE FROM schema_migrations WHERE version = (SELECT max(version) FROM schema_migrations)",
      []
    )

    assert_raise RuntimeError, ~r/schema does not match/, fn ->
      Installation.verify_schema!(Repo)
    end
  end

  test "rejects a future schema" do
    Repo.query!(
      "INSERT INTO schema_migrations (version, inserted_at) VALUES (99999999999999, now())",
      []
    )

    assert_raise RuntimeError, ~r/schema does not match/, fn ->
      Installation.verify_schema!(Repo)
    end
  end

  @tag maintenance_sandbox: :owner
  @tag :creates_roles
  test "rejects superuser credentials and accepts a role without ownership or privilege" do
    assert_raise RuntimeError, ~r/unprivileged/, fn ->
      Installation.verify_role!(MaintenanceRepo)
    end

    Repo.query!(
      "CREATE ROLE backfill_installation_test_role NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE",
      []
    )

    Repo.query!("SET LOCAL ROLE backfill_installation_test_role", [])
    assert :ok = Installation.verify_role!(MaintenanceRepo)

    Repo.query!("RESET ROLE", [])
    Repo.query!("GRANT CREATE ON SCHEMA public TO backfill_installation_test_role", [])
    Repo.query!("SET LOCAL ROLE backfill_installation_test_role", [])
    assert_raise RuntimeError, fn -> Installation.verify_role!(MaintenanceRepo) end

    Repo.query!("RESET ROLE", [])
    Repo.query!("REVOKE CREATE ON SCHEMA public FROM backfill_installation_test_role", [])
    Repo.query!("CREATE TABLE installation_role_fixture (value integer)", [])

    Repo.query!(
      "ALTER TABLE installation_role_fixture OWNER TO backfill_installation_test_role",
      []
    )

    Repo.query!("SET LOCAL ROLE backfill_installation_test_role", [])
    assert_raise RuntimeError, fn -> Installation.verify_role!(MaintenanceRepo) end
  end

  describe "legacy schema owner" do
    @describetag :creates_roles

    @describetag maintenance_sandbox: :owner

    setup do
      # Model the legacy schema owner independently of the runtime role.
      Repo.query!("""
      CREATE ROLE installation_owner NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE
      """)

      Repo.query!("ALTER SCHEMA public OWNER TO installation_owner", [])
      Repo.query!("ALTER TABLE tenants OWNER TO installation_owner", [])
      Repo.query!("SET LOCAL ROLE installation_owner", [])
      :ok
    end

    test "accepts the existing owner while enforcing tenant isolation" do
      assert :ok = Installation.verify_role!(MaintenanceRepo)
      assert :ok = Installation.verify_role!(MaintenanceRepo)

      Repo.query!("ALTER TABLE tenants NO FORCE ROW LEVEL SECURITY", [])

      assert_raise RuntimeError, fn -> Installation.verify_role!(MaintenanceRepo) end
    end

    test "rejects every privileged role flag" do
      assert :ok = Installation.verify_role!(MaintenanceRepo)

      for flag <- ["SUPERUSER", "BYPASSRLS", "CREATEDB", "CREATEROLE"] do
        Repo.query!("RESET ROLE", [])
        Repo.query!("ALTER ROLE installation_owner #{flag}", [])
        Repo.query!("SET LOCAL ROLE installation_owner", [])
        assert_raise RuntimeError, fn -> Installation.verify_role!(MaintenanceRepo) end
        Repo.query!("RESET ROLE", [])
        Repo.query!("ALTER ROLE installation_owner NO#{flag}", [])
        Repo.query!("SET LOCAL ROLE installation_owner", [])
        assert :ok = Installation.verify_role!(MaintenanceRepo)
      end
    end

    test "requires enabled, forced tenant isolation on every tenant-scoped table" do
      Repo.query!("CREATE TABLE installation_owner_fixture (tenant_id uuid)", [])
      assert_raise RuntimeError, fn -> Installation.verify_role!(MaintenanceRepo) end

      for statement <- [
            "ALTER TABLE installation_owner_fixture ENABLE ROW LEVEL SECURITY",
            "ALTER TABLE installation_owner_fixture FORCE ROW LEVEL SECURITY",
            """
            CREATE POLICY tenant_isolation ON installation_owner_fixture
              USING (tenant_id::text = current_setting('app.current_tenant', true))
              WITH CHECK (tenant_id::text = current_setting('app.current_tenant', true))
            """
          ] do
        Repo.query!(statement, [])
      end

      assert :ok = Installation.verify_role!(MaintenanceRepo)
      Repo.query!("ALTER TABLE installation_owner_fixture DISABLE ROW LEVEL SECURITY", [])
      assert_raise RuntimeError, fn -> Installation.verify_role!(MaintenanceRepo) end
      Repo.query!("ALTER TABLE installation_owner_fixture ENABLE ROW LEVEL SECURITY", [])
      Repo.query!("DROP POLICY tenant_isolation ON installation_owner_fixture", [])
      assert_raise RuntimeError, fn -> Installation.verify_role!(MaintenanceRepo) end
    end
  end
end
