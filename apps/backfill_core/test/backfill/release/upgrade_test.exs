# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.UpgradeTest do
  use Backfill.DataCase, async: false

  import Backfill.TenantsFixtures

  alias Backfill.Domains.Ledger
  alias Backfill.LedgerCI.CanonicalJSON
  alias Backfill.Platform.VaultKeyIsolation
  alias Backfill.Release.Upgrade
  alias Backfill.Resources.{Attachment, TenantSyncCursor, Upload}
  alias Backfill.Test.MaintenanceRepo

  @moduletag sandbox_isolation: "REPEATABLE READ"
  @cutoff ~D[2026-10-03]

  setup do
    previous =
      Map.new(~w(BACKFILL_UPGRADE_CUTOFF BACKFILL_UPGRADE_REPORT), &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(previous, fn
        {key, nil} -> System.delete_env(key)
        {key, value} -> System.put_env(key, value)
      end)
    end)

    {:ok, ciphertext} = Backfill.Vault.encrypt(VaultKeyIsolation.sentinel_plaintext())

    Repo.query!(
      """
      INSERT INTO vault_key_isolation_canaries (id, ciphertext, ciphertext_sha256)
      VALUES (1, $1, $2) ON CONFLICT (id) DO UPDATE
      SET ciphertext = EXCLUDED.ciphertext, ciphertext_sha256 = EXCLUDED.ciphertext_sha256
      """,
      [ciphertext, :crypto.hash(:sha256, ciphertext)]
    )

    tenant = tenant_fixture(%{functional_currency: "USD"})

    accounts =
      for {name, type} <- [{"Uncoded cash", "asset"}, {"Uncoded income", "revenue"}] do
        Ledger.create_canonical_account!(
          %{
            tenant_id: tenant.id,
            source_system: "csv_upload",
            source_id: Ecto.UUID.generate(),
            name: name,
            type: type
          },
          tenant: tenant.id,
          authorize?: false
        )
      end

    %{tenant: tenant, accounts: accounts}
  end

  test "requires one explicit ISO cutoff" do
    System.delete_env("BACKFILL_UPGRADE_CUTOFF")
    assert_raise ArgumentError, ~r/ISO date/, &Upgrade.cutoff!/0
    System.put_env("BACKFILL_UPGRADE_CUTOFF", "2026-02-30")
    assert_raise ArgumentError, ~r/ISO date/, &Upgrade.cutoff!/0
    System.put_env("BACKFILL_UPGRADE_CUTOFF", "2026-10-03")
    assert Upgrade.cutoff!() == @cutoff
  end

  @tag maintenance_sandbox: :app
  test "compares exact fixed-cutoff balances for uncoded UUID accounts across tenants", context do
    entry(context, @cutoff, :posted, "9007199254740993.12")
    entry(context, @cutoff, :pending_reversal, "100")
    entry(context, @cutoff, :reversed, "50")
    entry(context, Date.add(@cutoff, 1), :posted, "777")
    entry(context, @cutoff, :draft, "444")
    other_tenant = tenant_fixture(%{functional_currency: "CAD"})

    other_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: other_tenant.id,
          source_system: "csv_upload",
          source_id: Ecto.UUID.generate(),
          name: "Other uncoded account",
          type: "asset"
        },
        tenant: other_tenant.id,
        authorize?: false
      )

    first = snapshot()
    assert CanonicalJSON.encode!(first) == CanonicalJSON.encode!(snapshot())
    assert first.cutoff == "2026-10-03"
    [cash, income] = context.accounts
    assert cash.code == nil
    cash_row = Enum.find(first.balances, &(&1["account_id"] == cash.id))
    income_row = Enum.find(first.balances, &(&1["account_id"] == income.id))
    assert cash_row["tenant_id"] == context.tenant.id
    assert Decimal.equal?(cash_row["debits"], "9007199254741143.12")
    assert Decimal.equal?(income_row["credits"], cash_row["debits"])

    assert Enum.any?(first.balances, fn row ->
             row["tenant_id"] == other_tenant.id and row["account_id"] == other_account.id and
               row["functional_currency"] == "CAD" and Decimal.equal?(row["debits"], 0)
           end)

    # A future-dated journal is outside the cutoff balance, but remains protected evidence.
    entry(context, Date.add(@cutoff, 2), :posted, "1")
    changed = snapshot()
    assert first.balances == changed.balances
    refute first.fingerprints.journals == changed.fingerprints.journals
    refute first.fingerprints.journal_lines == changed.fingerprints.journal_lines
  end

  @tag maintenance_sandbox: :app
  test "unrelated schema additions and update timestamps do not change evidence", context do
    entry(context, @cutoff, :posted, "12.34")
    before = snapshot()

    with_maintenance_role(fn ->
      Repo.query!("ALTER TABLE finance_accounts ADD COLUMN upgrade_test_metadata text", [])

      Repo.query!(
        "UPDATE finance_accounts SET updated_at = now(), upgrade_test_metadata = 'added'",
        []
      )
    end)

    assert CanonicalJSON.encode!(before) == CanonicalJSON.encode!(snapshot())
  end

  @tag maintenance_sandbox: :app
  test "detects changed file ownership, source identity, and connector progress", context do
    now = DateTime.utc_now()
    tenant_id = context.tenant.id

    {attachment, cursor} =
      Repo.with_tenant(tenant_id, fn ->
        attachment =
          Repo.insert!(%Attachment{
            id: Ecto.UUID.generate(),
            tenant_id: tenant_id,
            record_type: "invoice",
            record_id: Ecto.UUID.generate(),
            filename: "receipt.pdf",
            storage_path: "#{tenant_id}/receipt.pdf",
            inserted_at: now,
            updated_at: now
          })

        Repo.insert!(%Upload{
          id: Ecto.UUID.generate(),
          tenant_id: tenant_id,
          filename: "receipt.pdf",
          sha256: String.duplicate("a", 64),
          storage_path: "#{tenant_id}/receipt.pdf",
          inserted_at: now,
          updated_at: now
        })

        cursor =
          Repo.insert!(%TenantSyncCursor{
            id: Ecto.UUID.generate(),
            tenant_id: tenant_id,
            connector: "mercury",
            connection_id: Ecto.UUID.generate(),
            stream: "transactions",
            cursor_value: "page-1",
            inserted_at: now,
            updated_at: now
          })

        {attachment, cursor}
      end)

    before = snapshot()

    Repo.with_tenant(tenant_id, fn ->
      Repo.query!("UPDATE attachments SET record_id = $1 WHERE id = $2", [
        Ecto.UUID.dump!(Ecto.UUID.generate()),
        Ecto.UUID.dump!(attachment.id)
      ])

      Repo.query!("UPDATE tenant_sync_cursors SET cursor_value = 'page-2' WHERE id = $1", [
        Ecto.UUID.dump!(cursor.id)
      ])

      [cash | _] = context.accounts

      Repo.query!("UPDATE finance_accounts SET source_id = 'changed-source' WHERE id = $1", [
        Ecto.UUID.dump!(cash.id)
      ])
    end)

    changed = snapshot()
    refute before.fingerprints.attachments == changed.fingerprints.attachments
    refute before.fingerprints.connector_cursors == changed.fingerprints.connector_cursors
    refute before.fingerprints.accounts == changed.fingerprints.accounts
    assert before.fingerprints.uploads == changed.fingerprints.uploads
  end

  test "refuses application-role evidence instead of silently omitting tenants" do
    Repo.query!("SET LOCAL ROLE backfill_app", [])

    assert_raise Postgrex.Error, ~r/row-level security/, fn ->
      Upgrade.snapshot!(Repo, @cutoff)
    end
  end

  @tag maintenance_sandbox: :app
  test "rejects corruption of actual credentials even when the Vault canary is readable" do
    user = Backfill.AccountsFixtures.user_fixture()

    Repo.query!("UPDATE users SET totp_secret = $1 WHERE id = $2", [
      <<1, 2, 3>>,
      Ecto.UUID.dump!(user.id)
    ])

    assert_raise RuntimeError, ~r/Recovery decryption failed on users.totp_secret/, fn ->
      with_maintenance_role(fn -> Upgrade.snapshot!(MaintenanceRepo, @cutoff) end)
    end
  end

  @tag maintenance_sandbox: :app
  test "writes private canonical evidence and refuses to replace an earlier report", context do
    entry(context, @cutoff, :posted, "12.34")
    path = Path.join(System.tmp_dir!(), "backfill-upgrade-#{Ecto.UUID.generate()}.json")
    System.put_env("BACKFILL_UPGRADE_REPORT", path)
    on_exit(fn -> File.rm(path) end)
    report = snapshot(fn -> Upgrade.write!(MaintenanceRepo, @cutoff) end)

    assert File.read!(path) == CanonicalJSON.encode!(report)
    assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600

    assert_raise File.Error, ~r/already exists/, fn ->
      snapshot(fn -> Upgrade.write!(MaintenanceRepo, @cutoff) end)
    end

    assert File.read!(path) == CanonicalJSON.encode!(report)
  end

  defp snapshot(fun \\ fn -> Upgrade.snapshot!(MaintenanceRepo, @cutoff) end) do
    # Preserve the outer sandbox's read/write mode when the production snapshot
    # sets its transaction read-only. Production runs in its own transaction.
    {:ok, report} =
      Repo.transaction(fn ->
        Repo.query!("SAVEPOINT upgrade_snapshot", [])

        try do
          with_maintenance_role(fun)
        after
          Repo.query!("ROLLBACK TO SAVEPOINT upgrade_snapshot", [])
          Repo.query!("RELEASE SAVEPOINT upgrade_snapshot", [])
        end
      end)

    report
  end

  defp entry(%{tenant: tenant, accounts: [cash, income]}, date, status, amount) do
    Ledger.create_journal_entry!(
      %{
        tenant_id: tenant.id,
        entry_date: date,
        status: status,
        lines: [
          %{tenant_id: tenant.id, line_number: 1, account_id: cash.id, debit_amount: amount},
          %{tenant_id: tenant.id, line_number: 2, account_id: income.id, credit_amount: amount}
        ]
      },
      tenant: tenant.id,
      authorize?: false
    )
  end
end
