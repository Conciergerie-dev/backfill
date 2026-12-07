# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.BankTransferTombstoneTest do
  @moduledoc """
  Integration tests for the tombstone reversal flow in the policy engine.

  Verifies that handle_tombstone correctly:
  - Supersedes draft/pending journal entries
  - Creates reversal entries for posted journal entries
  - Reverses active policy runs
  """
  use Backfill.DataCase, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"

  alias Backfill.Domains.Banking
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.BankTransferWorkflow
  alias Backfill.Ledger.JournalEntryReversal
  alias Backfill.Policies.Engine
  alias Backfill.Resources.CanonicalVersion
  import ExUnit.CaptureLog
  import Backfill.TenantsFixtures
  require Ash.Query

  setup do
    tenant = tenant_fixture(with_default_chart: true)

    from_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "fixture",
          source_id: "tomb_from_#{System.unique_integer([:positive])}",
          name: "Business Checking",
          code: "1010-T1",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        tenant: tenant.id
      )

    to_account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "fixture",
          source_id: "tomb_to_#{System.unique_integer([:positive])}",
          name: "Business Savings",
          code: "1010-T2",
          type: "asset",
          sub_type: "bank",
          active: true
        },
        tenant: tenant.id
      )

    {:ok, tenant: tenant, from_account: from_account, to_account: to_account}
  end

  defp create_transfer_with_je(ctx, opts \\ []) do
    amount = Keyword.get(opts, :amount, "1000.00")
    source_id = "tomb-test-#{System.unique_integer([:positive])}"

    {:ok, %{document_id: transfer_id, document_version_id: version_id}} =
      BankTransferWorkflow.process(ctx.tenant, %{
        "transfer_id" => source_id,
        "source_system" => "manual",
        "amount" => amount,
        "currency" => "USD",
        "transfer_date" => Date.to_iso8601(Date.utc_today()),
        "memo" => "Tombstone test transfer",
        "from_account_id" => ctx.from_account.id,
        "to_account_id" => ctx.to_account.id,
        "status" => "draft"
      })

    # Drain the policy queue so engine JEs are created synchronously
    Oban.drain_queue(queue: :policy_dispatch)

    {:ok, transfer} = Banking.get_bank_transfer(transfer_id, tenant: ctx.tenant.id)

    {:ok, version} =
      Backfill.Domains.Document.get_canonical_document_version(version_id, tenant: ctx.tenant.id)

    # Load the JE created by policy engine
    entries =
      Backfill.Resources.Finance.JournalEntry
      |> Ash.Query.filter(canonical_document_id == ^transfer_id)
      |> Ash.Query.set_tenant(ctx.tenant.id)
      |> Ash.read!()

    {transfer, version, entries}
  end

  describe "tombstone reversal of draft JEs" do
    test "supersedes draft journal entries when tombstone is created", ctx do
      {transfer, _version, entries} = create_transfer_with_je(ctx)

      # Verify we have a JE
      assert length(entries) >= 1
      original_je = hd(entries)

      # Check if the JE is in draft status (depends on posting_mode config)
      # If auto-posted, it'll be :posted; if not, :draft
      original_status = original_je.status

      # Create tombstone
      tombstone =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_tombstone, %{
          document_id: transfer.id,
          document_type: "finance.bank_transfer",
          tenant_id: ctx.tenant.id,
          reason: "Test void"
        })
        |> Ash.create!(tenant: ctx.tenant.id)

      # Run engine for tombstone
      {:ok, result} = Engine.run_for_canonical(tombstone)
      assert {:tombstone_reversed, count} = result
      assert count >= 1

      # Reload the original JE and check status
      refreshed_je =
        Ledger.read_one_journal_entry!(original_je.id, tenant: ctx.tenant.id)

      case original_status do
        status when status in [:draft, :pending] ->
          assert refreshed_je.status == :superseded

        status when status in [:posted, :pending_reversal] ->
          assert refreshed_je.status == :reversed

          # Should have a reversal entry
          reversal_entries =
            Backfill.Resources.Finance.JournalEntry
            |> Ash.Query.filter(reverses_entry_id == ^original_je.id)
            |> Ash.Query.set_tenant(ctx.tenant.id)
            |> Ash.read!()

          assert length(reversal_entries) == 1

        _ ->
          :ok
      end
    end
  end

  describe "tombstone reversal of posted JEs" do
    test "creates reversal entries for posted journal entries", ctx do
      {transfer, _version, entries} = create_transfer_with_je(ctx)
      assert length(entries) >= 1
      original_je = hd(entries)

      # If the JE was auto-posted, it should be :posted
      # If not auto-posted, manually post it for this test
      posted_je =
        if original_je.status != :posted do
          Ledger.post_journal_entry!(original_je, tenant: ctx.tenant.id)
        else
          original_je
        end

      assert posted_je.status == :posted

      # Create tombstone and run engine
      tombstone =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_tombstone, %{
          document_id: transfer.id,
          document_type: "finance.bank_transfer",
          tenant_id: ctx.tenant.id,
          reason: "Test reversal"
        })
        |> Ash.create!(tenant: ctx.tenant.id)

      {:ok, {:tombstone_reversed, count}} = Engine.run_for_canonical(tombstone)
      assert count >= 1

      # Original should be marked reversed
      refreshed_je = Ledger.read_one_journal_entry!(posted_je.id, tenant: ctx.tenant.id)
      assert refreshed_je.status == :reversed

      # Reversal entry should exist with opposite amounts
      reversal_entries =
        Backfill.Resources.Finance.JournalEntry
        |> Ash.Query.filter(reverses_entry_id == ^posted_je.id)
        |> Ash.Query.set_tenant(ctx.tenant.id)
        |> Ash.read!()

      assert length(reversal_entries) == 1
      reversal_je = hd(reversal_entries)
      reversal_je = Ash.load!(reversal_je, :lines, tenant: ctx.tenant.id)

      # Reversal should have 2 lines with swapped debit/credit
      assert length(reversal_je.lines) == 2
    end

    test "supersedes pending draft reversals before tombstone reversal", ctx do
      {transfer, _version, entries} = create_transfer_with_je(ctx)
      original_je = hd(entries)

      posted_je =
        if original_je.status != :posted do
          Ledger.post_journal_entry!(original_je, tenant: ctx.tenant.id)
        else
          original_je
        end

      posted_je = Ash.load!(posted_je, :lines, tenant: ctx.tenant.id)
      approval_set_id = Ecto.UUID.generate()

      draft_reversal_attrs =
        JournalEntryReversal.build_reversal_attrs(posted_je, ctx.tenant.id,
          status: :draft,
          approval_set_id: approval_set_id
        )

      draft_reversal =
        Ledger.create_journal_entry!(draft_reversal_attrs, tenant: ctx.tenant.id)

      {:ok, pending_je} =
        Ledger.mark_pending_reversal_journal_entry(
          posted_je,
          %{approval_set_id: approval_set_id},
          tenant: ctx.tenant.id
        )

      assert pending_je.status == :pending_reversal

      tombstone =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_tombstone, %{
          document_id: transfer.id,
          document_type: "finance.bank_transfer",
          tenant_id: ctx.tenant.id,
          reason: "Void while reversal is pending approval"
        })
        |> Ash.create!(tenant: ctx.tenant.id)

      assert {:ok, {:tombstone_reversed, count}} = Engine.run_for_canonical(tombstone)
      assert count >= 1

      superseded_draft = Ledger.read_one_journal_entry!(draft_reversal.id, tenant: ctx.tenant.id)
      reversed_original = Ledger.read_one_journal_entry!(posted_je.id, tenant: ctx.tenant.id)

      active_reversals =
        Backfill.Resources.Finance.JournalEntry
        |> Ash.Query.filter(
          reverses_entry_id == ^posted_je.id and status in [:draft, :posted, :pending_reversal]
        )
        |> Ash.Query.set_tenant(ctx.tenant.id)
        |> Ash.read!()

      assert superseded_draft.status == :superseded
      assert reversed_original.status == :reversed
      assert length(active_reversals) == 1
      assert hd(active_reversals).status == :posted
    end

    test "skips tombstone reversal when an active reversal already exists", ctx do
      {transfer, _version, entries} = create_transfer_with_je(ctx)
      original_je = hd(entries)

      posted_je =
        if original_je.status != :posted do
          Ledger.post_journal_entry!(original_je, tenant: ctx.tenant.id)
        else
          original_je
        end

      posted_je = Ash.load!(posted_je, :lines, tenant: ctx.tenant.id)

      reversal_attrs =
        JournalEntryReversal.build_reversal_attrs(posted_je, ctx.tenant.id, status: :posted)

      existing_reversal =
        Ledger.create_journal_entry!(reversal_attrs, tenant: ctx.tenant.id)

      tombstone =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_tombstone, %{
          document_id: transfer.id,
          document_type: "finance.bank_transfer",
          tenant_id: ctx.tenant.id,
          reason: "Void with pre-existing reversal"
        })
        |> Ash.create!(tenant: ctx.tenant.id)

      log =
        capture_log(fn ->
          assert {:ok, {:tombstone_reversed, count}} = Engine.run_for_canonical(tombstone)
          assert count >= 1
        end)

      assert log =~ "Skipping tombstone reversal because an active reversal already exists"

      active_reversals =
        Backfill.Resources.Finance.JournalEntry
        |> Ash.Query.filter(
          reverses_entry_id == ^posted_je.id and status in [:draft, :posted, :pending_reversal]
        )
        |> Ash.Query.set_tenant(ctx.tenant.id)
        |> Ash.read!()

      refreshed_original = Ledger.read_one_journal_entry!(posted_je.id, tenant: ctx.tenant.id)

      assert refreshed_original.status == :posted
      assert Enum.map(active_reversals, & &1.id) == [existing_reversal.id]
    end
  end

  describe "tombstone with multiple JEs" do
    test "reverses all active entries for a document", ctx do
      {transfer, v1, _entries1} = create_transfer_with_je(ctx)

      # Create a second version (simulating an update) to get a second JE
      {:ok, updated} =
        Banking.update_bank_transfer(
          transfer,
          %{amount: Decimal.new("2000.00")},
          tenant: ctx.tenant.id
        )

      # Create second version for the update and run policies
      amount_str = Decimal.to_string(updated.amount)

      payload_map = %{
        "document_type" => "finance.bank_transfer",
        "amount" => amount_str,
        "total_amount" => amount_str,
        "from_account_id" => to_string(updated.from_account_id),
        "to_account_id" => to_string(updated.to_account_id),
        "transfer_date" => to_string(updated.transfer_date),
        "memo" => updated.memo,
        "source_system" => updated.source_system
      }

      {:ok, v2} =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_from_canonical, %{
          tenant_id: ctx.tenant.id,
          document_id: updated.id,
          document_type: "finance.bank_transfer",
          canonical: %{
            occurred_at: updated.transfer_date,
            recorded_at: DateTime.utc_now(),
            total_amount: amount_str,
            currency: updated.currency,
            source_system: updated.source_system
          },
          payload_map: payload_map,
          payload_hash: Backfill.Documents.Hash.compute_hash(payload_map),
          parent_version_id: v1.id
        })
        |> Ash.create(tenant: ctx.tenant.id, authorize?: false)

      {:ok, _} = Engine.run_for_canonical(v2)

      # Should have entries from both versions
      _all_entries_before =
        Backfill.Resources.Finance.JournalEntry
        |> Ash.Query.filter(canonical_document_id == ^transfer.id)
        |> Ash.Query.set_tenant(ctx.tenant.id)
        |> Ash.read!()

      # Create tombstone
      tombstone =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_tombstone, %{
          document_id: transfer.id,
          document_type: "finance.bank_transfer",
          tenant_id: ctx.tenant.id,
          reason: "Test void"
        })
        |> Ash.create!(tenant: ctx.tenant.id)

      {:ok, _result} = Engine.run_for_canonical(tombstone)

      # All original (non-reversal) entries should be reversed or superseded
      all_entries_after =
        Backfill.Resources.Finance.JournalEntry
        |> Ash.Query.filter(canonical_document_id == ^transfer.id)
        |> Ash.Query.set_tenant(ctx.tenant.id)
        |> Ash.read!()

      original_entries =
        Enum.reject(all_entries_after, fn je -> je.reverses_entry_id != nil end)

      assert Enum.all?(original_entries, fn je ->
               je.status in [:reversed, :superseded]
             end)
    end
  end

  describe "policy runs" do
    test "tombstone reverses active policy runs", ctx do
      {transfer, _version, _entries} = create_transfer_with_je(ctx)

      # Check runs exist before tombstone
      runs_before =
        Backfill.Resources.PolicyRun
        |> Ash.Query.filter(canonical_document_id == ^transfer.id)
        |> Ash.Query.set_tenant(ctx.tenant.id)
        |> Ash.read!()

      assert length(runs_before) >= 1

      # Tombstone
      tombstone =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_tombstone, %{
          document_id: transfer.id,
          document_type: "finance.bank_transfer",
          tenant_id: ctx.tenant.id,
          reason: "Test void"
        })
        |> Ash.create!(tenant: ctx.tenant.id)

      {:ok, _result} = Engine.run_for_canonical(tombstone)

      # Runs should now be superseded
      runs_after =
        Backfill.Resources.PolicyRun
        |> Ash.Query.filter(
          canonical_document_id == ^transfer.id and
            status not in [:reversed, :superseded, :failed]
        )
        |> Ash.Query.set_tenant(ctx.tenant.id)
        |> Ash.read!()

      assert runs_after == []
    end
  end
end
