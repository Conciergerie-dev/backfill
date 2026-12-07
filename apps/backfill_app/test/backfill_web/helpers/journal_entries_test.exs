# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Helpers.JournalEntriesTest do
  use Backfill.DataCase, async: true

  alias BackfillWeb.Helpers.JournalEntries
  alias Backfill.Domains.Ledger
  import Backfill.TenantsFixtures

  describe "load_for_versions/2" do
    test "returns empty list for empty versions" do
      tenant = tenant_fixture()
      assert JournalEntries.load_for_versions([], tenant.id) == []
    end

    test "returns empty list when versions have no journal entries" do
      tenant = tenant_fixture()

      # Create a fake version struct (no actual DB record needed)
      versions = [
        %{id: Ecto.UUID.generate()},
        %{id: Ecto.UUID.generate()}
      ]

      assert JournalEntries.load_for_versions(versions, tenant.id) == []
    end
  end

  describe "load_for_version_ids/2" do
    test "returns empty list for empty version ids" do
      tenant = tenant_fixture()
      assert JournalEntries.load_for_version_ids([], tenant.id) == []
    end

    test "returns empty list when no matching journal entries exist" do
      tenant = tenant_fixture()
      version_ids = [Ecto.UUID.generate(), Ecto.UUID.generate()]

      assert JournalEntries.load_for_version_ids(version_ids, tenant.id) == []
    end

    test "loads journal entries with accounts for version" do
      tenant = tenant_fixture()

      # Create an account
      {:ok, account} =
        Ledger.create_canonical_account(
          %{
            tenant_id: tenant.id,
            name: "Cash",
            code: "1000",
            type: "asset",
            source_system: "manual",
            source_id: "test_cash_#{Ecto.UUID.generate()}",
            active: true
          },
          tenant: tenant.id
        )

      # Create a journal entry directly (without a real canonical version)
      version_id = Ecto.UUID.generate()

      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            canonical_document_version_id: version_id,
            entry_date: Date.utc_today(),
            status: :posted,
            memo: "Test entry",
            lines: [
              %{
                tenant_id: tenant.id,
                account_id: account.id,
                line_number: 1,
                debit_amount: Decimal.new("100.00"),
                credit_amount: nil,
                memo: "Debit"
              },
              %{
                tenant_id: tenant.id,
                account_id: account.id,
                line_number: 2,
                debit_amount: nil,
                credit_amount: Decimal.new("100.00"),
                memo: "Credit"
              }
            ]
          },
          tenant: tenant.id
        )

      # Load entries
      [loaded_entry] = JournalEntries.load_for_version_ids([version_id], tenant.id)

      assert loaded_entry.id == entry.id
      assert loaded_entry.status == :posted
      assert length(loaded_entry.lines) == 2

      # Verify account is loaded on lines
      line = hd(loaded_entry.lines)
      assert line.account.name == "Cash"
      assert line.account.code == "1000"
    end
  end
end
