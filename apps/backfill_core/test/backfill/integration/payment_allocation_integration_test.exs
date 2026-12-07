# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Integration.PaymentAllocationIntegrationTest do
  @moduledoc """
  Integration tests for multi-invoice payment allocation flow.

  Tests the complete flow:
  1. Create invoices
  2. Record payment with allocations via PaymentService
  3. Verify invoice status transitions
  4. Verify document edges created
  """
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.DocumentGraph
  alias Backfill.Finance.PaymentService
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  require Ash.Query

  describe "PaymentService.record_payment/3" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()
      %{tenant: tenant}
    end

    test "creates payment and updates invoice to paid when fully allocated", %{tenant: tenant} do
      # Create an invoice
      invoice = create_invoice!(tenant, "INV-001", Decimal.new("100.00"))

      # Record payment for full amount
      allocations = %{invoice.source_id => Decimal.new("100.00")}

      assert {:ok, payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("100.00"),
                   currency: "USD",
                   payment_method: "check",
                   occurred_at: ~U[2026-01-15 12:00:00Z]
                 },
                 allocations
               )

      assert payment.id != nil
      assert Decimal.equal?(payment.amount, Decimal.new("100.00"))

      # Verify invoice is marked as paid
      updated_invoice = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert updated_invoice.payment_status == :paid
    end

    test "marks invoice as partially_paid for partial allocation", %{tenant: tenant} do
      # Create an invoice
      invoice = create_invoice!(tenant, "INV-002", Decimal.new("200.00"))

      # Record partial payment
      allocations = %{invoice.source_id => Decimal.new("50.00")}

      assert {:ok, _payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("50.00"),
                   currency: "USD",
                   payment_method: "ach",
                   occurred_at: ~U[2026-01-15 12:00:00Z]
                 },
                 allocations
               )

      # Verify invoice is marked as partially_paid
      updated_invoice = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert updated_invoice.payment_status == :partially_paid
    end

    test "allocates payment across multiple invoices", %{tenant: tenant} do
      # Create multiple invoices
      inv1 = create_invoice!(tenant, "INV-MULTI-1", Decimal.new("100.00"))
      inv2 = create_invoice!(tenant, "INV-MULTI-2", Decimal.new("150.00"))
      inv3 = create_invoice!(tenant, "INV-MULTI-3", Decimal.new("200.00"))

      # Allocate payment: fully pay inv1, partial inv2, skip inv3
      allocations = %{
        inv1.source_id => Decimal.new("100.00"),
        inv2.source_id => Decimal.new("50.00")
      }

      assert {:ok, payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("150.00"),
                   currency: "USD",
                   payment_method: "check",
                   occurred_at: ~U[2026-01-15 12:00:00Z]
                 },
                 allocations
               )

      # Payment should store allocations in metadata
      assert payment.metadata["allocations"] != nil

      # Verify invoice statuses
      assert Ash.get!(Invoice, inv1.id, tenant: tenant.id).payment_status == :paid
      assert Ash.get!(Invoice, inv2.id, tenant: tenant.id).payment_status == :partially_paid
      # inv3 should remain open (not allocated)
      assert Ash.get!(Invoice, inv3.id, tenant: tenant.id).payment_status == :unpaid
    end

    test "creates document edges for allocations", %{tenant: tenant} do
      invoice = create_invoice!(tenant, "INV-EDGE-1", Decimal.new("100.00"))

      allocations = %{invoice.source_id => Decimal.new("100.00")}

      assert {:ok, payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("100.00"),
                   currency: "USD",
                   payment_method: "card",
                   occurred_at: ~U[2026-01-15 12:00:00Z]
                 },
                 allocations
               )

      # Verify document edge was created
      edges = DocumentGraph.get_edges(payment.id, tenant.id)

      assert length(edges) >= 1

      settles_edge = Enum.find(edges, &(&1.edge_type == :settles))
      assert settles_edge != nil
      assert settles_edge.target_document_id == invoice.id
    end

    test "creates unapplied payment when no allocations provided", %{tenant: tenant} do
      assert {:ok, payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("500.00"),
                   currency: "USD",
                   payment_method: "wire",
                   occurred_at: ~U[2026-01-15 12:00:00Z]
                 },
                 %{}
               )

      assert payment.id != nil
      assert Decimal.equal?(payment.amount, Decimal.new("500.00"))

      # No edges should be created for unapplied payment
      edges = DocumentGraph.get_edges(payment.id, tenant.id)
      assert edges == []
    end

    test "enqueues RunPoliciesWorker for payment", %{tenant: tenant} do
      invoice = create_invoice!(tenant, "INV-POLICY-1", Decimal.new("100.00"))
      allocations = %{invoice.source_id => Decimal.new("100.00")}

      assert {:ok, _payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("100.00"),
                   currency: "USD",
                   occurred_at: ~U[2026-01-15 12:00:00Z]
                 },
                 allocations
               )

      # Verify policy worker was enqueued (from PaymentReactor)
      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) >= 1
    end
  end

  # Helpers

  defp create_invoice!(tenant, source_id, total_amount) do
    {:ok, invoice} =
      create_canonical_invoice(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: source_id,
          document_number: source_id,
          document_type: "finance.invoice",
          currency: "USD",
          total_amount: Decimal.to_string(total_amount),
          approval_status: :approved,
          payment_status: :unpaid
        },
        tenant: tenant.id
      )

    invoice
  end
end
