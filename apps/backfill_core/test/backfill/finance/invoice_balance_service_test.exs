# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.InvoiceBalanceServiceTest do
  use Backfill.DataCase, async: true

  alias Backfill.DocumentGraph
  alias Backfill.Domains.Finance
  alias Backfill.Finance.InvoiceBalanceService
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    %{tenant: tenant}
  end

  describe "recalculate/2" do
    test "sets balance_due to total_amount when no settlements", %{tenant: tenant} do
      invoice = create_invoice!(tenant, "INV-BAL-1", Decimal.new("500.00"))

      {:ok, updated} = InvoiceBalanceService.recalculate(tenant.id, invoice.id)

      assert Decimal.equal?(updated.amount_paid, Decimal.new(0))
      assert Decimal.equal?(updated.balance_due, Decimal.new("500.00"))
      assert updated.approval_status == :approved
      assert updated.payment_status == :unpaid
    end

    test "calculates balance from single payment edge", %{tenant: tenant} do
      invoice = create_invoice!(tenant, "INV-BAL-2", Decimal.new("1000.00"))
      payment_id = Ash.UUID.generate()

      create_settles_edge!(tenant.id, payment_id, "payment", invoice.id, "400.00")

      {:ok, updated} = InvoiceBalanceService.recalculate(tenant.id, invoice.id)

      assert Decimal.equal?(updated.amount_paid, Decimal.new("400.00"))
      assert Decimal.equal?(updated.balance_due, Decimal.new("600.00"))
      assert updated.payment_status == :partially_paid
    end

    test "marks invoice as paid when fully settled", %{tenant: tenant} do
      invoice = create_invoice!(tenant, "INV-BAL-3", Decimal.new("250.00"))
      payment_id = Ash.UUID.generate()

      create_settles_edge!(tenant.id, payment_id, "payment", invoice.id, "250.00")

      {:ok, updated} = InvoiceBalanceService.recalculate(tenant.id, invoice.id)

      assert Decimal.equal?(updated.amount_paid, Decimal.new("250.00"))
      assert Decimal.equal?(updated.balance_due, Decimal.new("0"))
      assert updated.payment_status == :paid
    end

    test "sums multiple settlement edges (payment + credit memo)", %{tenant: tenant} do
      invoice = create_invoice!(tenant, "INV-BAL-4", Decimal.new("1000.00"))
      payment_id = Ash.UUID.generate()
      credit_memo_id = Ash.UUID.generate()

      create_settles_edge!(tenant.id, payment_id, "payment", invoice.id, "600.00")
      create_settles_edge!(tenant.id, credit_memo_id, "credit_memo", invoice.id, "400.00")

      {:ok, updated} = InvoiceBalanceService.recalculate(tenant.id, invoice.id)

      assert Decimal.equal?(updated.amount_paid, Decimal.new("1000.00"))
      assert Decimal.equal?(updated.balance_due, Decimal.new("0"))
      assert updated.payment_status == :paid
    end

    test "handles partial payment from multiple sources", %{tenant: tenant} do
      invoice = create_invoice!(tenant, "INV-BAL-5", Decimal.new("1000.00"))
      payment1_id = Ash.UUID.generate()
      payment2_id = Ash.UUID.generate()

      create_settles_edge!(tenant.id, payment1_id, "payment", invoice.id, "300.00")
      create_settles_edge!(tenant.id, payment2_id, "payment", invoice.id, "200.00")

      {:ok, updated} = InvoiceBalanceService.recalculate(tenant.id, invoice.id)

      assert Decimal.equal?(updated.amount_paid, Decimal.new("500.00"))
      assert Decimal.equal?(updated.balance_due, Decimal.new("500.00"))
      assert updated.payment_status == :partially_paid
    end
  end

  describe "recalculate_for_customer/2" do
    test "recalculates all open invoices for a customer", %{tenant: tenant} do
      customer = create_customer!(tenant)

      inv1 = create_invoice!(tenant, "INV-CUST-1", Decimal.new("500.00"), customer.id)
      inv2 = create_invoice!(tenant, "INV-CUST-2", Decimal.new("300.00"), customer.id)

      payment_id = Ash.UUID.generate()
      create_settles_edge!(tenant.id, payment_id, "payment", inv1.id, "500.00")

      results = InvoiceBalanceService.recalculate_for_customer(tenant.id, customer.id)

      assert length(results) == 2

      updated_inv1 = Ash.get!(Invoice, inv1.id, tenant: tenant.id)
      updated_inv2 = Ash.get!(Invoice, inv2.id, tenant: tenant.id)

      assert updated_inv1.payment_status == :paid
      assert Decimal.equal?(updated_inv2.balance_due, Decimal.new("300.00"))
    end
  end

  # Helpers

  defp create_invoice!(tenant, source_id, total_amount, customer_id \\ nil) do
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
          payment_status: :unpaid,
          customer_id: customer_id
        },
        tenant: tenant.id
      )

    invoice
  end

  defp create_customer!(tenant) do
    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "cust-#{System.unique_integer([:positive])}",
            "name" => "Test Customer #{System.unique_integer([:positive])}"
          }
        },
        tenant: tenant.id
      )

    customer
  end

  defp create_settles_edge!(tenant_id, source_id, source_type, target_id, amount) do
    {:ok, _edge} =
      DocumentGraph.create_edge(
        tenant_id,
        {source_id, source_type},
        {target_id, "invoice"},
        :settles,
        source_system: "test",
        metadata: %{"amount" => amount}
      )
  end
end
