# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.PaymentServiceTest do
  @moduledoc """
  Unit tests for PaymentService focusing on:
  - record_payment/3 edge cases (source_id generation, currency defaults, invoice_id logic)
  - apply_allocation/4 (entirely new coverage)
  """
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.DocumentGraph
  alias Backfill.Domains.Document
  alias Backfill.Finance.PaymentService
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  @occurred_at ~U[2026-01-15 12:00:00Z]

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    %{tenant: tenant}
  end

  describe "record_payment/3" do
    test "generates source_id when not provided", %{tenant: tenant} do
      assert {:ok, payment} =
               PaymentService.record_payment(tenant, %{
                 amount: Decimal.new("50.00"),
                 payment_method: "check",
                 occurred_at: @occurred_at
               })

      assert payment.source_id =~
               ~r/^manual-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
    end

    test "stores reference numbers separately from generated source_id", %{tenant: tenant} do
      assert {:ok, payment} =
               PaymentService.record_payment(tenant, %{
                 amount: Decimal.new("50.00"),
                 payment_method: "check",
                 occurred_at: @occurred_at,
                 reference_number: "CHK-1234"
               })

      assert payment.source_id =~
               ~r/^manual-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/

      refute payment.source_id == "CHK-1234"

      {:ok, version} = Document.get_latest_document_version(payment.id, tenant: tenant.id)
      assert version.payload["reference_number"] == "CHK-1234"
    end

    test "uses provided source_id", %{tenant: tenant} do
      assert {:ok, payment} =
               PaymentService.record_payment(tenant, %{
                 amount: Decimal.new("75.00"),
                 source_id: "CHK-9999",
                 payment_method: "check",
                 occurred_at: @occurred_at
               })

      assert payment.source_id == "CHK-9999"
    end

    test "defaults currency to USD", %{tenant: tenant} do
      assert {:ok, payment} =
               PaymentService.record_payment(tenant, %{
                 amount: Decimal.new("25.00"),
                 payment_method: "ach",
                 occurred_at: @occurred_at
               })

      assert payment.currency == "USD"
    end

    test "sets invoice_id for single-invoice allocation", %{tenant: tenant} do
      invoice = create_invoice!(tenant, "INV-SINGLE-1", Decimal.new("100.00"))

      assert {:ok, payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("100.00"),
                   payment_method: "check",
                   occurred_at: @occurred_at
                 },
                 %{invoice.source_id => Decimal.new("100.00")}
               )

      assert payment.invoice_id == invoice.source_id
    end

    test "sets invoice_id nil for multi-invoice allocation", %{tenant: tenant} do
      inv1 = create_invoice!(tenant, "INV-MULTI-A", Decimal.new("100.00"))
      inv2 = create_invoice!(tenant, "INV-MULTI-B", Decimal.new("100.00"))

      assert {:ok, payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("200.00"),
                   payment_method: "check",
                   occurred_at: @occurred_at
                 },
                 %{
                   inv1.source_id => Decimal.new("100.00"),
                   inv2.source_id => Decimal.new("100.00")
                 }
               )

      refute payment.invoice_id
    end

    test "succeeds when allocation references nonexistent invoice", %{tenant: tenant} do
      assert {:ok, payment} =
               PaymentService.record_payment(
                 tenant,
                 %{
                   amount: Decimal.new("100.00"),
                   payment_method: "check",
                   occurred_at: @occurred_at
                 },
                 %{"GHOST-INV" => Decimal.new("100.00")}
               )

      assert payment.id != nil
    end

    test "quarantines a payment without an accounting date", %{tenant: tenant} do
      assert {:error, {:invalid_payload, errors, %{quarantine_id: quarantine_id}}} =
               PaymentService.record_payment(tenant, %{
                 amount: Decimal.new("50.00"),
                 payment_method: "check"
               })

      assert errors.accounting_date == ["is required; provide one of occurred_at"]
      assert is_binary(quarantine_id)
    end
  end

  describe "apply_allocation/4" do
    test "applies allocation and marks invoice paid", %{tenant: tenant} do
      # Create unapplied payment
      {:ok, payment} =
        PaymentService.record_payment(tenant, %{
          amount: Decimal.new("100.00"),
          payment_method: "wire",
          occurred_at: @occurred_at
        })

      # Create invoice
      invoice = create_invoice!(tenant, "INV-ALLOC-1", Decimal.new("100.00"))

      # Apply allocation
      assert :ok =
               PaymentService.apply_allocation(
                 tenant,
                 payment.id,
                 invoice.source_id,
                 Decimal.new("100.00")
               )

      # Verify invoice is paid
      updated_invoice = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert updated_invoice.payment_status == :paid
    end

    test "applies partial allocation", %{tenant: tenant} do
      {:ok, payment} =
        PaymentService.record_payment(tenant, %{
          amount: Decimal.new("50.00"),
          payment_method: "wire",
          occurred_at: @occurred_at
        })

      invoice = create_invoice!(tenant, "INV-ALLOC-2", Decimal.new("200.00"))

      assert :ok =
               PaymentService.apply_allocation(
                 tenant,
                 payment.id,
                 invoice.source_id,
                 Decimal.new("50.00")
               )

      updated_invoice = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert updated_invoice.payment_status == :partially_paid
    end

    test "returns error for nonexistent payment_id", %{tenant: tenant} do
      fake_id = Ash.UUID.generate()

      assert {:error, _} =
               PaymentService.apply_allocation(
                 tenant,
                 fake_id,
                 "INV-NOPE",
                 Decimal.new("10.00")
               )
    end

    test "creates settles edge between payment and invoice", %{tenant: tenant} do
      {:ok, payment} =
        PaymentService.record_payment(tenant, %{
          amount: Decimal.new("100.00"),
          payment_method: "wire",
          occurred_at: @occurred_at
        })

      invoice = create_invoice!(tenant, "INV-EDGE-ALLOC", Decimal.new("100.00"))

      :ok =
        PaymentService.apply_allocation(
          tenant,
          payment.id,
          invoice.source_id,
          Decimal.new("100.00")
        )

      edges = DocumentGraph.get_edges(payment.id, tenant.id)
      settles_edge = Enum.find(edges, &(&1.edge_type == :settles))
      assert settles_edge != nil
      assert settles_edge.target_document_id == invoice.id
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
