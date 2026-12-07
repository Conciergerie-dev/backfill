# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.JournalEntryTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Ledger
  alias Backfill.Ledger.JournalEntryReversal
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.TenantsFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    Backfill.Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  describe "create_journal_entry/2" do
    test "creates a journal entry with valid attributes", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        entry_date: Date.utc_today(),
        entry_number: "JE-001",
        memo: "Test journal entry",
        status: :draft
      }

      {:ok, entry} = Ledger.create_journal_entry(attrs, tenant: tenant.id)

      assert entry.entry_date == Date.utc_today()
      assert entry.entry_number == "JE-001"
      assert entry.memo == "Test journal entry"
      assert entry.status == :draft
      assert entry.tenant_id == tenant.id
    end

    test "creates a journal entry with lines", %{tenant: tenant} do
      # Get account IDs for the lines
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      cash_account = Enum.find(accounts, &(&1.code == "1000"))
      revenue_account = Enum.find(accounts, &(&1.code == "4000"))

      attrs = %{
        tenant_id: tenant.id,
        entry_date: Date.utc_today(),
        entry_number: "JE-002",
        memo: "Entry with lines",
        lines: [
          %{
            tenant_id: tenant.id,
            line_number: 1,
            account_id: cash_account.id,
            account_code: cash_account.code,
            debit_amount: Decimal.new("100.00")
          },
          %{
            tenant_id: tenant.id,
            line_number: 2,
            account_id: revenue_account.id,
            account_code: revenue_account.code,
            credit_amount: Decimal.new("100.00")
          }
        ]
      }

      {:ok, entry} = Ledger.create_journal_entry(attrs, tenant: tenant.id, load: [:lines])

      assert length(entry.lines) == 2

      debit_line = Enum.find(entry.lines, &(&1.line_number == 1))
      credit_line = Enum.find(entry.lines, &(&1.line_number == 2))

      assert Decimal.equal?(debit_line.debit_amount, Decimal.new("100.00"))
      assert is_nil(debit_line.credit_amount)
      assert Decimal.equal?(credit_line.credit_amount, Decimal.new("100.00"))
      assert is_nil(credit_line.debit_amount)
    end

    test "legacy code-only lines resolve account_id at the resource boundary", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        entry_date: Date.utc_today(),
        entry_number: "JE-LEGACY-CODE-ONLY",
        lines: [
          %{
            tenant_id: tenant.id,
            line_number: 1,
            account_code: "1000",
            debit_amount: Decimal.new("100.00")
          },
          %{
            tenant_id: tenant.id,
            line_number: 2,
            account_code: "4000",
            credit_amount: Decimal.new("100.00")
          }
        ]
      }

      {:ok, entry} = Ledger.create_journal_entry(attrs, tenant: tenant.id, load: [:lines])

      assert Enum.all?(entry.lines, & &1.account_id)
      assert Enum.find(entry.lines, &(&1.account_code == "1000")).account_id
      assert Enum.find(entry.lines, &(&1.account_code == "4000")).account_id
    end

    test "defaults status to draft", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        entry_date: Date.utc_today(),
        entry_number: "JE-003"
      }

      {:ok, entry} = Ledger.create_journal_entry(attrs, tenant: tenant.id)

      assert entry.status == :draft
    end

    test "requires entry_date", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        entry_number: "JE-004"
      }

      assert {:error, _} = Ledger.create_journal_entry(attrs, tenant: tenant.id)
    end
  end

  describe "post_journal_entry/2" do
    test "posts a draft entry and sets posted_at", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-POST-001",
            status: :draft
          },
          tenant: tenant.id
        )

      assert entry.status == :draft
      assert is_nil(entry.posted_at)

      {:ok, posted_entry} = Ledger.post_journal_entry(entry, tenant: tenant.id)

      assert posted_entry.status == :posted
      assert not is_nil(posted_entry.posted_at)
    end

    test "rejects posting an already posted entry", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-POST-002",
            status: :draft
          },
          tenant: tenant.id
        )

      {:ok, posted_entry} = Ledger.post_journal_entry(entry, tenant: tenant.id)

      assert {:error, _} = Ledger.post_journal_entry(posted_entry, tenant: tenant.id)

      {:ok, reloaded} = Ledger.read_one_journal_entry(posted_entry.id, tenant: tenant.id)
      assert reloaded.status == :posted
      assert DateTime.compare(reloaded.posted_at, posted_entry.posted_at) == :eq
    end
  end

  describe "currency snapshots" do
    test "reversal copies rate provenance and swaps both amount representations", %{
      tenant: tenant
    } do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      cash_account = Enum.find(accounts, &(&1.code == "1000"))
      revenue_account = Enum.find(accounts, &(&1.code == "4000"))

      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: ~D[2026-07-10],
            currency: "JPY",
            functional_currency: "USD",
            primary_transaction_currency: "JPY",
            rate_date: ~D[2026-07-10],
            rate_provenance: %{source: "manual"},
            currency_schema_version: 1,
            currency_conversion_status: :complete,
            lineage_kind: :system_adjustment,
            lineage_key: "fx-revaluation:run-1",
            lines: [
              currency_line(tenant.id, cash_account, 1, :debit),
              currency_line(tenant.id, revenue_account, 2, :credit)
            ]
          },
          tenant: tenant.id,
          load: [:lines]
        )

      reversal = JournalEntryReversal.build_reversal_attrs(entry, tenant.id)

      assert reversal.effective_date == ~D[2026-07-10]
      assert reversal.posting_period == "2026-07"
      assert reversal.functional_currency == "USD"
      assert reversal.primary_transaction_currency == "JPY"
      assert reversal.rate_provenance == %{"source" => "manual"}
      assert reversal.currency_conversion_status == :complete
      assert reversal.lineage_kind == :system_adjustment
      assert reversal.lineage_key == "fx-revaluation:run-1:reversal"

      debit_reversal = Enum.find(reversal.lines, &(&1.line_number == 1))
      assert Decimal.equal?(debit_reversal.transaction_credit_amount, "100")
      assert Decimal.equal?(debit_reversal.functional_credit_amount, "0.62")
      assert debit_reversal.exchange_rate_source == "manual"
      assert debit_reversal.metadata == %{"settlement_allocation_key" => "allocation-1"}
    end
  end

  describe "update_draft_journal_entry/2" do
    test "updates a draft entry", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-UPDATE-001",
            memo: "Original memo",
            status: :draft
          },
          tenant: tenant.id
        )

      {:ok, updated} =
        Ledger.update_draft_journal_entry(
          entry,
          %{memo: "Updated memo"},
          tenant: tenant.id
        )

      assert updated.memo == "Updated memo"
    end

    test "fails to update a posted entry", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-UPDATE-002",
            status: :draft
          },
          tenant: tenant.id
        )

      {:ok, posted_entry} = Ledger.post_journal_entry(entry, tenant: tenant.id)

      assert {:error, _} =
               Ledger.update_draft_journal_entry(
                 posted_entry,
                 %{memo: "Should fail"},
                 tenant: tenant.id
               )
    end

    test "replaces lines when updating", %{tenant: tenant} do
      {:ok, accounts} = Ledger.list_canonical_accounts(tenant: tenant.id)
      cash_account = Enum.find(accounts, &(&1.code == "1000"))
      revenue_account = Enum.find(accounts, &(&1.code == "4000"))
      expense_account = Enum.find(accounts, &(&1.code == "5000"))

      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-REPLACE-001",
            status: :draft,
            lines: [
              %{
                tenant_id: tenant.id,
                line_number: 1,
                account_id: cash_account.id,
                account_code: cash_account.code,
                debit_amount: Decimal.new("50.00")
              },
              %{
                tenant_id: tenant.id,
                line_number: 2,
                account_id: revenue_account.id,
                account_code: revenue_account.code,
                credit_amount: Decimal.new("50.00")
              }
            ]
          },
          tenant: tenant.id,
          load: [:lines]
        )

      assert length(entry.lines) == 2

      # Update with completely new lines
      {:ok, updated} =
        Ledger.update_draft_journal_entry(
          entry,
          %{
            lines: [
              %{
                tenant_id: tenant.id,
                line_number: 1,
                account_id: expense_account.id,
                account_code: expense_account.code,
                debit_amount: Decimal.new("200.00")
              },
              %{
                tenant_id: tenant.id,
                line_number: 2,
                account_id: cash_account.id,
                account_code: cash_account.code,
                credit_amount: Decimal.new("200.00")
              }
            ]
          },
          tenant: tenant.id,
          load: [:lines]
        )

      assert length(updated.lines) == 2

      new_debit = Enum.find(updated.lines, &(&1.line_number == 1))
      assert new_debit.account_code == "5000"
      assert Decimal.equal?(new_debit.debit_amount, Decimal.new("200.00"))
    end
  end

  describe "update_journal_entry_memo/3" do
    test "updates memo on a draft entry", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-MEMO-001",
            memo: "Original",
            status: :draft
          },
          tenant: tenant.id
        )

      {:ok, updated} =
        Ledger.update_journal_entry_memo(entry, %{memo: "Updated memo"}, tenant: tenant.id)

      assert updated.memo == "Updated memo"
    end

    test "updates memo on a posted entry", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-MEMO-002",
            memo: "Before posting",
            status: :draft
          },
          tenant: tenant.id
        )

      {:ok, posted} = Ledger.post_journal_entry(entry, tenant: tenant.id)
      assert posted.status == :posted

      {:ok, updated} =
        Ledger.update_journal_entry_memo(posted, %{memo: "After posting"}, tenant: tenant.id)

      assert updated.memo == "After posting"
      assert updated.status == :posted
    end

    test "updates memo on a reversed entry", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-MEMO-003",
            status: :draft
          },
          tenant: tenant.id
        )

      {:ok, posted} = Ledger.post_journal_entry(entry, tenant: tenant.id)

      {:ok, pending} =
        Ledger.mark_pending_reversal_journal_entry(posted, %{}, tenant: tenant.id)

      {:ok, reversed} = Ledger.mark_reversed_journal_entry(pending, tenant: tenant.id)
      assert reversed.status == :reversed

      {:ok, updated} =
        Ledger.update_journal_entry_memo(reversed, %{memo: "Note on reversed"}, tenant: tenant.id)

      assert updated.memo == "Note on reversed"
      assert updated.status == :reversed
    end

    test "can clear memo by setting to nil", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-MEMO-004",
            memo: "Has a memo",
            status: :draft
          },
          tenant: tenant.id
        )

      {:ok, posted} = Ledger.post_journal_entry(entry, tenant: tenant.id)

      {:ok, updated} =
        Ledger.update_journal_entry_memo(posted, %{memo: nil}, tenant: tenant.id)

      assert is_nil(updated.memo)
    end
  end

  describe "read_one_journal_entry/2" do
    test "reads an entry by ID", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-READ-001"
          },
          tenant: tenant.id
        )

      {:ok, found} = Ledger.read_one_journal_entry(entry.id, tenant: tenant.id)

      assert found.id == entry.id
      assert found.entry_number == "JE-READ-001"
    end

    test "returns error for non-existent ID", %{tenant: tenant} do
      assert {:error, _} =
               Ledger.read_one_journal_entry(Ecto.UUID.generate(), tenant: tenant.id)
    end
  end

  describe "list_journal_entries/1" do
    test "lists all journal entries for tenant", %{tenant: tenant} do
      {:ok, _} =
        Ledger.create_journal_entry(
          %{tenant_id: tenant.id, entry_date: Date.utc_today(), entry_number: "JE-LIST-001"},
          tenant: tenant.id
        )

      {:ok, _} =
        Ledger.create_journal_entry(
          %{tenant_id: tenant.id, entry_date: Date.utc_today(), entry_number: "JE-LIST-002"},
          tenant: tenant.id
        )

      {:ok, entries} = Ledger.list_journal_entries(tenant: tenant.id)

      assert length(entries) >= 2
      numbers = Enum.map(entries, & &1.entry_number)
      assert "JE-LIST-001" in numbers
      assert "JE-LIST-002" in numbers
    end
  end

  describe "status transitions" do
    test "mark_pending_reversal_journal_entry/2 sets status to pending_reversal", %{
      tenant: tenant
    } do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{tenant_id: tenant.id, entry_date: Date.utc_today(), entry_number: "JE-REV-001"},
          tenant: tenant.id
        )

      {:ok, posted} = Ledger.post_journal_entry(entry, tenant: tenant.id)
      approval_set_id = Ecto.UUID.generate()

      {:ok, pending_reversal} =
        Ledger.mark_pending_reversal_journal_entry(
          posted,
          %{approval_set_id: approval_set_id},
          tenant: tenant.id
        )

      assert pending_reversal.status == :pending_reversal
      assert pending_reversal.approval_set_id == approval_set_id
    end

    test "mark_reversed_journal_entry/2 sets status to reversed", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{tenant_id: tenant.id, entry_date: Date.utc_today(), entry_number: "JE-REV-002"},
          tenant: tenant.id
        )

      {:ok, posted} = Ledger.post_journal_entry(entry, tenant: tenant.id)

      {:ok, pending} =
        Ledger.mark_pending_reversal_journal_entry(posted, %{}, tenant: tenant.id)

      {:ok, reversed} = Ledger.mark_reversed_journal_entry(pending, tenant: tenant.id)

      assert reversed.status == :reversed
    end

    test "mark_reversed_journal_entry/2 rejects draft entries", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{tenant_id: tenant.id, entry_date: Date.utc_today(), entry_number: "JE-REV-003"},
          tenant: tenant.id
        )

      assert {:error, _} = Ledger.mark_reversed_journal_entry(entry, tenant: tenant.id)

      {:ok, reloaded} = Ledger.read_one_journal_entry(entry.id, tenant: tenant.id)
      assert reloaded.status == :draft
    end

    test "mark_superseded_journal_entry/2 sets status and timestamp", %{tenant: tenant} do
      {:ok, entry} =
        Ledger.create_journal_entry(
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-SUPER-001",
            status: :draft
          },
          tenant: tenant.id
        )

      new_version_id = Ecto.UUID.generate()

      {:ok, superseded} =
        Ledger.mark_superseded_journal_entry(
          entry,
          %{superseded_by_version_id: new_version_id},
          tenant: tenant.id
        )

      assert superseded.status == :superseded
      assert superseded.superseded_by_version_id == new_version_id
      assert not is_nil(superseded.superseded_at)
    end
  end

  describe "status constraint" do
    test "status must be one of valid values", %{tenant: tenant} do
      # Try to create with invalid status - Ash should reject this
      assert_raise Ash.Error.Invalid, fn ->
        JournalEntry
        |> Ash.Changeset.for_create(
          :create,
          %{
            tenant_id: tenant.id,
            entry_date: Date.utc_today(),
            entry_number: "JE-INVALID",
            status: :invalid_status
          }
        )
        |> Ash.create!(tenant: tenant.id)
      end
    end
  end

  defp currency_line(tenant_id, account, line_number, side) do
    amounts =
      case side do
        :debit ->
          %{
            debit_amount: Decimal.new("100"),
            transaction_debit_amount: Decimal.new("100"),
            functional_debit_amount: Decimal.new("0.62")
          }

        :credit ->
          %{
            credit_amount: Decimal.new("100"),
            transaction_credit_amount: Decimal.new("100"),
            functional_credit_amount: Decimal.new("0.62")
          }
      end

    Map.merge(amounts, %{
      tenant_id: tenant_id,
      line_number: line_number,
      account_id: account.id,
      account_code: account.code,
      transaction_currency: "JPY",
      functional_currency: "USD",
      exchange_rate: Decimal.new("0.0062"),
      exchange_rate_date: ~D[2026-07-10],
      exchange_rate_source: "manual",
      exchange_rate_metadata: %{rate_id: Ash.UUID.generate()},
      valuation_basis: :current,
      metadata: %{settlement_allocation_key: "allocation-1"}
    })
  end
end
