# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.ExpenseTombstoneTest do
  @moduledoc """
  Tests that voiding an approved expense creates a tombstone canonical version
  and reverses the associated journal entries.
  """
  use Backfill.DataCase, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.{AccountsFixtures, Actor}
  alias Backfill.Domains.Finance
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.{ExpenseReactor, ExpenseWorkflow}
  alias Backfill.Policies.Engine
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.JournalEntry
  alias Backfill.Resources.TenantConnection
  import Backfill.TenantsFixtures
  require Ash.Query

  setup do
    tenant = tenant_fixture(with_default_chart: true)
    {user, ^tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})

    connection =
      TenantConnection
      |> Ash.Changeset.for_create(:create, %{
        connector: "test",
        connection_id: "test_conn_#{System.unique_integer([:positive])}",
        label: "Test Connection",
        enabled: true,
        config: %{}
      })
      |> Ash.create!(tenant: tenant.id)

    {:ok, tenant: tenant, connection: connection, actor: Actor.new(user, tenant, tenant_user)}
  end

  defp create_expense_with_je(%{tenant: tenant, connection: connection}) do
    %{expense: expense, version: version} = create_expense(tenant, connection, "with-je")

    {:ok, [policy_result]} = Engine.run_for_canonical(version)
    {:ok, run} = policy_result

    %{expense: expense, journal_entry_id: run.journal_entry_id}
  end

  defp create_expense(tenant, connection, suffix) do
    payload = %{
      "expense_id" => "exp_void_#{suffix}_#{System.unique_integer([:positive])}",
      "vendor_name" => "Test Vendor",
      "amount" => "500.00",
      "currency" => "USD",
      "expense_date" => Date.to_string(Date.utc_today()),
      "category" => "Office Supplies",
      "description" => "Test expense for void",
      "approval_status" => "approved",
      "source_system" => "test",
      "connection_id" => connection.id
    }

    # Create expense + canonical version via reactor
    {:ok, reactor_result} =
      Reactor.run(ExpenseReactor, %{tenant: tenant, payload: payload})

    version =
      CanonicalVersion
      |> Ash.Query.filter(id == ^reactor_result.document_version_id)
      |> Ash.Query.set_tenant(tenant.id)
      |> Ash.read_one!()

    expense = Finance.get_expense!(reactor_result.document_id, tenant: tenant.id)

    %{expense: expense, version: version}
  end

  defp void_expense(ctx, expense, key) do
    {:ok, voided} =
      ExpenseWorkflow.perform_action(ctx.tenant, expense, :void, %{},
        actor: ctx.actor,
        actor_provenance: [
          surface: :ui,
          action: :void,
          idempotency_key: key,
          correlation_id: "correlation-#{key}",
          executor_id: "expense-tombstone-test",
          executor_version: "test-v1",
          executor_digest: String.duplicate("d", 64)
        ]
      )

    tombstone =
      CanonicalVersion
      |> Ash.Query.filter(document_id == ^expense.id and version_type == :tombstone)
      |> Ash.Query.set_tenant(ctx.tenant.id)
      |> Ash.read_one!()

    {voided, tombstone}
  end

  describe "voiding an approved expense" do
    test "creates tombstone and reverses journal entries", ctx do
      %{expense: expense, journal_entry_id: je_id} = create_expense_with_je(ctx)

      # Verify JE exists and is posted
      je = Ledger.read_one_journal_entry!(je_id, tenant: ctx.tenant.id)
      assert je.status == :posted

      # Void through the authenticated Expense writer and run the policy for its tombstone.
      {voided, tombstone} = void_expense(ctx, expense, "void-with-je-#{expense.id}")
      assert voided.approval_status == :void

      assert {:ok, {:tombstone_reversed, _count}} = Engine.run_for_canonical(tombstone)

      assert tombstone.version_type == :tombstone
      assert tombstone.document_id == expense.id

      # Check all JEs for this document
      all_entries =
        JournalEntry
        |> Ash.Query.filter(canonical_document_id == ^expense.id)
        |> Ash.Query.set_tenant(ctx.tenant.id)
        |> Ash.read!()

      # Should have at least 2 entries: original + reversal
      assert length(all_entries) >= 2

      # Original JE should now be reversed
      original_je = Ledger.read_one_journal_entry!(je_id, tenant: ctx.tenant.id)
      assert original_je.status in [:reversed, :superseded]

      # Reversal JE should exist
      reversal_entries = Enum.filter(all_entries, fn je -> je.reverses_entry_id != nil end)
      assert length(reversal_entries) >= 1
      reversal = hd(reversal_entries)
      assert reversal.reverses_entry_id == je_id
      assert reversal.status == :posted

      # Reversal lines should have swapped debit/credit
      reversal = Ash.load!(reversal, :lines, tenant: ctx.tenant.id)
      original_je_loaded = Ash.load!(original_je, :lines, tenant: ctx.tenant.id)

      original_debit = Enum.find(original_je_loaded.lines, & &1.debit_amount)

      reversal_credit =
        Enum.find(reversal.lines, fn l ->
          l.account_id == original_debit.account_id and l.credit_amount
        end)

      assert reversal_credit
      assert Decimal.equal?(reversal_credit.credit_amount, original_debit.debit_amount)
    end

    test "tombstone with no prior JEs succeeds gracefully", ctx do
      # Create a canonical head without running its posting policy, then void it atomically.
      %{expense: expense} = create_expense(ctx.tenant, ctx.connection, "without-je")
      {_voided, tombstone} = void_expense(ctx, expense, "void-without-je-#{expense.id}")

      assert tombstone.version_type == :tombstone
      assert {:ok, {:tombstone_reversed, 0}} = Engine.run_for_canonical(tombstone)
    end
  end
end
