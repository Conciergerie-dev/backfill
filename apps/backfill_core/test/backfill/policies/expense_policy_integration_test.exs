# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.ExpensePolicyIntegrationTest do
  @moduledoc """
  Integration tests for expense → CanonicalVersion → policy execution → JournalEntry flow.

  Tests the complete pipeline: ExpenseReactor creates Expense + CanonicalVersion + enqueues
  RunPoliciesWorker, which executes ExpensePack to create JournalEntry.
  """
  use Backfill.DataCase, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Domains.Ledger
  alias Backfill.Domains.Workflow
  alias Backfill.Inbound.Finance.ExpenseReactor
  alias Backfill.Policies.Engine
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.TenantConnection
  alias Backfill.Workers.RunPoliciesWorker
  import Backfill.TenantsFixtures
  require Ash.Query

  describe "expense policy execution integration" do
    setup do
      tenant = tenant_fixture(with_default_chart: true)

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

      {:ok, tenant: tenant, connection: connection}
    end

    test "expense reactor creates version and enqueues policy", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "expense_id" => "exp_#{System.unique_integer([:positive])}",
        "vendor_name" => "Office Depot",
        "amount" => "125.00",
        "currency" => "USD",
        "expense_date" => Date.to_string(Date.utc_today()),
        "category" => "Office Supplies",
        "description" => "Printer paper",
        "status" => "approved",
        "source_system" => "test",
        "connection_id" => connection.id
      }

      # Run the reactor
      {:ok, result} =
        Reactor.run(ExpenseReactor, %{tenant: tenant, payload: payload})

      # Verify Expense document created
      assert result.document_type == "finance.expense"
      assert result.document_id
      assert result.document_version_id

      # Verify CanonicalVersion created with correct document_type
      version_id = result.document_version_id

      version =
        CanonicalVersion
        |> Ash.Query.filter(id == ^version_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert version.document_type == "finance.expense"
      assert version.document_id == result.document_id

      # Verify Oban job enqueued
      assert_enqueued(
        worker: RunPoliciesWorker,
        args: %{version_id: result.document_version_id, tenant_id: tenant.id}
      )
    end

    test "running policy creates journal entry for expense", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "expense_id" => "exp_je_#{System.unique_integer([:positive])}",
        "vendor_name" => "Amazon",
        "amount" => "250.00",
        "currency" => "USD",
        "expense_date" => Date.to_string(Date.utc_today()),
        "category" => "Software",
        "description" => "AWS subscription",
        "status" => "approved",
        "source_system" => "test",
        "connection_id" => connection.id
      }

      # Create expense and version via reactor
      {:ok, reactor_result} =
        Reactor.run(ExpenseReactor, %{tenant: tenant, payload: payload})

      # Load the version for policy execution
      version_id = reactor_result.document_version_id

      version =
        CanonicalVersion
        |> Ash.Query.filter(id == ^version_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      # Run policy execution directly
      {:ok, [policy_result]} = Engine.run_for_canonical(version)
      assert {:ok, run} = policy_result
      assert run.status == :completed
      assert run.journal_entry_id

      # Verify Journal Entry created
      je = Ledger.read_one_journal_entry!(run.journal_entry_id, tenant: tenant.id)
      assert je.status == :posted
      assert je.memo =~ "Software" or je.memo =~ "Amazon"

      # Load and verify lines
      je = Ash.load!(je, :lines, tenant: tenant.id)
      assert length(je.lines) == 2

      # Expense debit line
      expense_line = Enum.find(je.lines, & &1.debit_amount)
      assert expense_line
      assert Decimal.equal?(expense_line.debit_amount, Decimal.new("250.00"))

      # Cash credit line
      cash_line = Enum.find(je.lines, & &1.credit_amount)
      assert cash_line
      assert Decimal.equal?(cash_line.credit_amount, Decimal.new("250.00"))
    end

    test "worker performs policy execution successfully", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "expense_id" => "exp_worker_#{System.unique_integer([:positive])}",
        "vendor_name" => "Staples",
        "amount" => "75.00",
        "currency" => "USD",
        "expense_date" => Date.to_string(Date.utc_today()),
        "category" => "Office Supplies",
        "status" => "approved",
        "source_system" => "test",
        "connection_id" => connection.id
      }

      {:ok, result} =
        Reactor.run(ExpenseReactor, %{tenant: tenant, payload: payload})

      # Execute the worker directly
      job_args = %{"version_id" => result.document_version_id, "tenant_id" => tenant.id}
      job = %Oban.Job{args: job_args}

      assert :ok = RunPoliciesWorker.perform(job)

      # Verify JE was created
      runs =
        Workflow.list_policy_runs!(
          query: [filter: [canonical_document_version_id: result.document_version_id]],
          tenant: tenant.id
        )

      assert length(runs) == 1
      run = hd(runs)
      assert run.status == :completed
      assert run.journal_entry_id
    end
  end
end
