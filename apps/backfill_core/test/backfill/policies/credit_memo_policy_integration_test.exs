# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.CreditMemoPolicyIntegrationTest do
  @moduledoc """
  Integration tests for credit memo → CanonicalVersion → policy execution → JournalEntry flow.

  Tests the complete pipeline: CreditMemoReactor creates CreditMemo + CanonicalVersion + enqueues
  RunPoliciesWorker, which executes CreditMemoPack to create JournalEntry.
  """
  use Backfill.DataCase, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.CreditMemoReactor
  alias Backfill.Policies.Engine
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.TenantConnection
  alias Backfill.Workers.RunPoliciesWorker
  import Backfill.TenantsFixtures
  require Ash.Query

  describe "credit memo policy execution integration" do
    setup do
      tenant = tenant_fixture(with_default_chart: true)

      connection =
        Ash.create!(
          TenantConnection,
          %{
            connector: "test",
            connection_id: "test_#{System.unique_integer([:positive])}",
            label: "Test Connection",
            enabled: true,
            config: %{}
          },
          tenant: tenant.id
        )

      {:ok, tenant: tenant, connection: connection}
    end

    test "credit memo reactor creates version and enqueues policy", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "memo_id" => "cm_#{System.unique_integer([:positive])}",
        "connection_id" => connection.id,
        "document_number" => "CM-001",
        "customer_id" => "cus_123",
        "invoice_id" => "inv_456",
        "total_amount" => "100.00",
        "currency" => "USD",
        "status" => "open",
        "issued_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "source_system" => "test"
      }

      # Run the reactor
      {:ok, result} =
        Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: payload})

      # Verify result
      assert result.document_type == "credit_memo"
      assert result.document_id
      assert result.document_version_id

      # Verify CanonicalVersion created
      version_id = result.document_version_id

      version =
        CanonicalVersion
        |> Ash.Query.filter(id == ^version_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert version.document_type == "credit_memo"
      assert version.document_id == result.document_id

      # Verify Oban job enqueued
      assert_enqueued(
        worker: RunPoliciesWorker,
        args: %{version_id: result.document_version_id, tenant_id: tenant.id}
      )
    end

    test "running policy creates journal entry for credit memo", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "memo_id" => "cm_je_#{System.unique_integer([:positive])}",
        "connection_id" => connection.id,
        "document_number" => "CM-002",
        "customer_id" => "cus_456",
        "customer_name" => "Test Customer",
        "invoice_id" => "inv_789",
        "applied_document_currency" => "USD",
        "total_amount" => "250.00",
        "currency" => "USD",
        "status" => "open",
        "issued_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "source_system" => "test"
      }

      # Create credit memo and version via reactor
      {:ok, reactor_result} =
        Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: payload})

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
      assert je.memo =~ "Credit Memo"

      # Load and verify lines
      je = Ash.load!(je, :lines, tenant: tenant.id)
      assert length(je.lines) >= 2

      # Revenue debit line (contra)
      debit_line = Enum.find(je.lines, & &1.debit_amount)
      assert debit_line

      # AR credit line
      credit_line = Enum.find(je.lines, & &1.credit_amount)
      assert credit_line
      assert Decimal.equal?(credit_line.credit_amount, Decimal.new("250.00"))
    end

    test "credit memo update creates new version with parent chain", %{
      tenant: tenant,
      connection: connection
    } do
      base_id = "cm_update_#{System.unique_integer([:positive])}"

      # First credit memo
      payload_v1 = %{
        "memo_id" => base_id,
        "connection_id" => connection.id,
        "document_number" => "CM-003",
        "customer_id" => "cus_789",
        "total_amount" => "100.00",
        "currency" => "USD",
        "status" => "open",
        "issued_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "source_system" => "test"
      }

      {:ok, result_v1} =
        Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: payload_v1})

      # Update with different amount
      payload_v2 = %{
        "memo_id" => base_id,
        "connection_id" => connection.id,
        "document_number" => "CM-003",
        "customer_id" => "cus_789",
        "total_amount" => "150.00",
        "currency" => "USD",
        "status" => "applied",
        "issued_at" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "source_system" => "test"
      }

      {:ok, result_v2} =
        Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: payload_v2})

      # Same document, different versions
      assert result_v1.document_id == result_v2.document_id
      assert result_v1.document_version_id != result_v2.document_version_id

      # V2 should have V1 as parent
      v2_id = result_v2.document_version_id

      v2 =
        CanonicalVersion
        |> Ash.Query.filter(id == ^v2_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert v2.parent_version_id == result_v1.document_version_id
      assert is_map(v2.changes)
    end
  end
end
