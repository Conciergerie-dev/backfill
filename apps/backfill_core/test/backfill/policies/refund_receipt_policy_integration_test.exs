# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.RefundReceiptPolicyIntegrationTest do
  @moduledoc """
  Integration tests for refund receipt → CanonicalVersion → policy execution → JournalEntry flow.

  Tests the complete pipeline: RefundReceiptReactor creates RefundReceipt + CanonicalVersion + enqueues
  RunPoliciesWorker, which executes RefundReceiptPack to create JournalEntry.
  """
  use Backfill.DataCase, async: false

  @moduletag sandbox_isolation: "REPEATABLE READ"
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.RefundReceiptReactor
  alias Backfill.Policies.Engine
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.TenantConnection
  alias Backfill.Workers.RunPoliciesWorker
  import Backfill.TenantsFixtures
  require Ash.Query

  describe "refund receipt policy execution integration" do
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

    test "refund receipt reactor creates version and enqueues policy", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "refund_id" => "ref_#{System.unique_integer([:positive])}",
        "connection_id" => connection.id,
        "document_number" => "REF-001",
        "customer_id" => "cus_123",
        "payment_id" => "pay_456",
        "total_amount" => "100.00",
        "currency" => "USD",
        "status" => "succeeded",
        "reason" => "Customer request",
        "refund_date" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "source_system" => "test"
      }

      # Run the reactor
      {:ok, result} =
        Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: payload})

      # Verify result
      assert result.document_type == "refund_receipt"
      assert result.document_id
      assert result.document_version_id

      # Verify CanonicalVersion created
      version_id = result.document_version_id

      version =
        CanonicalVersion
        |> Ash.Query.filter(id == ^version_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert version.document_type == "refund_receipt"
      assert version.document_id == result.document_id

      # Verify Oban job enqueued
      assert_enqueued(
        worker: RunPoliciesWorker,
        args: %{version_id: result.document_version_id, tenant_id: tenant.id}
      )
    end

    test "running policy creates journal entry for refund receipt", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "refund_id" => "ref_je_#{System.unique_integer([:positive])}",
        "connection_id" => connection.id,
        "document_number" => "REF-002",
        "customer_id" => "cus_456",
        "customer_name" => "Test Customer",
        "payment_id" => "pay_789",
        "original_payment_currency" => "USD",
        "total_amount" => "250.00",
        "currency" => "USD",
        "status" => "succeeded",
        "reason" => "Product return",
        "refund_date" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "source_system" => "test"
      }

      # Create refund receipt and version via reactor
      {:ok, reactor_result} =
        Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: payload})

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
      assert je.memo =~ "Product return"

      # Load and verify lines
      je = Ash.load!(je, :lines, tenant: tenant.id)
      assert length(je.lines) == 2

      # Refund expense debit line
      debit_line = Enum.find(je.lines, & &1.debit_amount)
      assert debit_line
      assert Decimal.equal?(debit_line.debit_amount, Decimal.new("250.00"))

      # Cash credit line
      credit_line = Enum.find(je.lines, & &1.credit_amount)
      assert credit_line
      assert Decimal.equal?(credit_line.credit_amount, Decimal.new("250.00"))
    end

    test "refund receipt update creates new version with parent chain", %{
      tenant: tenant,
      connection: connection
    } do
      base_id = "ref_update_#{System.unique_integer([:positive])}"

      # First refund receipt
      payload_v1 = %{
        "refund_id" => base_id,
        "connection_id" => connection.id,
        "document_number" => "REF-003",
        "customer_id" => "cus_789",
        "total_amount" => "100.00",
        "currency" => "USD",
        "status" => "pending",
        "reason" => "Initial refund",
        "refund_date" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "source_system" => "test"
      }

      {:ok, result_v1} =
        Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: payload_v1})

      # Update with different amount
      payload_v2 = %{
        "refund_id" => base_id,
        "connection_id" => connection.id,
        "document_number" => "REF-003",
        "customer_id" => "cus_789",
        "total_amount" => "150.00",
        "currency" => "USD",
        "status" => "succeeded",
        "reason" => "Adjusted refund",
        "refund_date" => DateTime.utc_now() |> DateTime.to_iso8601(),
        "source_system" => "test"
      }

      {:ok, result_v2} =
        Reactor.run(RefundReceiptReactor, %{tenant: tenant, payload: payload_v2})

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
