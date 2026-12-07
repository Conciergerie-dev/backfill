# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Queries.CustomerBalanceTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Finance
  alias Backfill.Ledger.Queries.CustomerBalance
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    customer = create_customer!(tenant)
    %{tenant: tenant, customer: customer}
  end

  describe "balance/2" do
    test "returns zero balance for customer with no invoices", %{
      tenant: tenant,
      customer: customer
    } do
      result = CustomerBalance.balance(tenant.id, customer.id)

      assert Decimal.equal?(result.total_invoiced, Decimal.new(0))
      assert Decimal.equal?(result.total_paid, Decimal.new(0))
      assert Decimal.equal?(result.balance_due, Decimal.new(0))
      assert Decimal.equal?(result.unapplied_credits, Decimal.new(0))
      assert Decimal.equal?(result.net_balance, Decimal.new(0))
    end

    test "returns balance with open invoices", %{tenant: tenant, customer: customer} do
      create_invoice!(tenant, "INV-QB-1", Decimal.new("500.00"), customer.id)
      create_invoice!(tenant, "INV-QB-2", Decimal.new("300.00"), customer.id)

      result = CustomerBalance.balance(tenant.id, customer.id)

      assert Decimal.equal?(result.total_invoiced, Decimal.new("800.00"))
      assert Decimal.equal?(result.balance_due, Decimal.new("800.00"))
      assert Decimal.equal?(result.net_balance, Decimal.new("800.00"))
    end

    test "accounts for unapplied credits", %{tenant: tenant, customer: customer} do
      create_invoice!(tenant, "INV-QB-3", Decimal.new("1000.00"), customer.id)
      create_credit_memo!(tenant, customer, Decimal.new("200.00"))

      result = CustomerBalance.balance(tenant.id, customer.id)

      assert Decimal.equal?(result.balance_due, Decimal.new("1000.00"))
      assert Decimal.equal?(result.unapplied_credits, Decimal.new("200.00"))
      assert Decimal.equal?(result.net_balance, Decimal.new("800.00"))
    end

    test "excludes draft invoices from balance_due", %{tenant: tenant, customer: customer} do
      create_invoice!(tenant, "INV-QB-OPEN", Decimal.new("500.00"), customer.id)
      create_invoice!(tenant, "INV-QB-DRAFT", Decimal.new("300.00"), customer.id, nil, "draft")

      result = CustomerBalance.balance(tenant.id, customer.id)

      assert Decimal.equal?(result.balance_due, Decimal.new("500.00"))
      assert Decimal.equal?(result.net_balance, Decimal.new("500.00"))
    end

    test "excludes paid invoices from balance_due", %{tenant: tenant, customer: customer} do
      create_invoice!(tenant, "INV-QB-OPEN2", Decimal.new("500.00"), customer.id)
      create_invoice!(tenant, "INV-QB-PAID", Decimal.new("300.00"), customer.id, nil, "paid")

      result = CustomerBalance.balance(tenant.id, customer.id)

      assert Decimal.equal?(result.balance_due, Decimal.new("500.00"))
      assert Decimal.equal?(result.net_balance, Decimal.new("500.00"))
    end

    test "excludes void credit memos from unapplied credits", %{
      tenant: tenant,
      customer: customer
    } do
      create_invoice!(tenant, "INV-QB-4", Decimal.new("500.00"), customer.id)
      create_credit_memo!(tenant, customer, Decimal.new("100.00"), "void")

      result = CustomerBalance.balance(tenant.id, customer.id)

      assert Decimal.equal?(result.unapplied_credits, Decimal.new(0))
    end
  end

  test "balances and credits stay in their transaction currency", %{
    tenant: tenant,
    customer: customer
  } do
    create_invoice!(tenant, "mixed-usd", Decimal.new("100"), customer.id)
    create_invoice!(tenant, "mixed-eur", Decimal.new("100"), customer.id, nil, "open", "EUR")
    create_credit_memo!(tenant, customer, Decimal.new("20"), "open", "EUR")

    result = CustomerBalance.balance(tenant.id, customer.id)

    assert is_nil(result.balance_due)
    assert is_nil(result.net_balance)
    assert Decimal.equal?(result.totals_by_currency["USD"].net_balance, Decimal.new("100"))
    assert Decimal.equal?(result.totals_by_currency["EUR"].balance_due, Decimal.new("100"))
    assert Decimal.equal?(result.totals_by_currency["EUR"].net_balance, Decimal.new("80"))
  end

  test "credit-only currencies are included without offsetting invoices in another currency", %{
    tenant: tenant,
    customer: customer
  } do
    create_invoice!(tenant, "credit-only-usd", Decimal.new("100"), customer.id)
    create_credit_memo!(tenant, customer, Decimal.new("20"), "open", "EUR")

    result = CustomerBalance.balance(tenant.id, customer.id)

    assert is_nil(result.net_balance)
    assert Decimal.equal?(result.totals_by_currency["USD"].net_balance, Decimal.new("100"))
    assert Decimal.equal?(result.totals_by_currency["EUR"].balance_due, Decimal.new("0"))
    assert Decimal.equal?(result.totals_by_currency["EUR"].net_balance, Decimal.new("-20"))
  end

  describe "open_invoices/2" do
    test "returns open invoices sorted by date", %{tenant: tenant, customer: customer} do
      create_invoice!(tenant, "INV-OI-1", Decimal.new("500.00"), customer.id, ~D[2026-01-15])
      create_invoice!(tenant, "INV-OI-2", Decimal.new("300.00"), customer.id, ~D[2026-01-10])

      invoices = CustomerBalance.open_invoices(tenant.id, customer.id)

      assert length(invoices) == 2
      assert hd(invoices).document_number == "INV-OI-2"
    end

    test "excludes paid invoices", %{tenant: tenant, customer: customer} do
      create_invoice!(tenant, "INV-OI-3", Decimal.new("500.00"), customer.id, nil, "paid")
      create_invoice!(tenant, "INV-OI-4", Decimal.new("300.00"), customer.id)

      invoices = CustomerBalance.open_invoices(tenant.id, customer.id)

      assert length(invoices) == 1
      assert hd(invoices).document_number == "INV-OI-4"
    end

    test "excludes draft invoices", %{tenant: tenant, customer: customer} do
      create_invoice!(tenant, "INV-OI-5", Decimal.new("500.00"), customer.id, nil, "draft")
      create_invoice!(tenant, "INV-OI-6", Decimal.new("300.00"), customer.id)

      invoices = CustomerBalance.open_invoices(tenant.id, customer.id)

      assert length(invoices) == 1
      assert hd(invoices).document_number == "INV-OI-6"
    end
  end

  describe "unapplied_credits/2" do
    test "returns credit memos with remaining balance", %{tenant: tenant, customer: customer} do
      create_credit_memo!(tenant, customer, Decimal.new("500.00"))
      create_credit_memo!(tenant, customer, Decimal.new("200.00"))

      credits = CustomerBalance.unapplied_credits(tenant.id, customer.id)

      assert length(credits) == 2
    end

    test "excludes void credit memos", %{tenant: tenant, customer: customer} do
      create_credit_memo!(tenant, customer, Decimal.new("500.00"))
      create_credit_memo!(tenant, customer, Decimal.new("200.00"), "void")

      credits = CustomerBalance.unapplied_credits(tenant.id, customer.id)

      assert length(credits) == 1
    end
  end

  describe "open_invoice_count/2" do
    test "counts open invoices", %{tenant: tenant, customer: customer} do
      create_invoice!(tenant, "INV-CNT-1", Decimal.new("500.00"), customer.id)
      create_invoice!(tenant, "INV-CNT-2", Decimal.new("300.00"), customer.id)
      create_invoice!(tenant, "INV-CNT-3", Decimal.new("100.00"), customer.id, nil, "paid")

      assert CustomerBalance.open_invoice_count(tenant.id, customer.id) == 2
    end
  end

  # Helpers

  defp create_invoice!(
         tenant,
         source_id,
         total_amount,
         customer_id,
         document_date \\ nil,
         status \\ "open",
         currency \\ "USD"
       ) do
    {approval_status, payment_status} =
      case status do
        "draft" -> {:draft, nil}
        "paid" -> {:approved, :paid}
        _ -> {:approved, :unpaid}
      end

    balance_due = if payment_status == :paid, do: Decimal.new(0), else: total_amount

    {:ok, invoice} =
      create_canonical_invoice(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: source_id,
          document_number: source_id,
          document_type: "finance.invoice",
          currency: currency,
          total_amount: Decimal.to_string(total_amount),
          approval_status: approval_status,
          payment_status: payment_status,
          customer_id: customer_id,
          document_date: document_date,
          balance_due: balance_due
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

  defp create_credit_memo!(tenant, customer, total_amount, status \\ "open", currency \\ "USD") do
    {:ok, memo} =
      create_canonical_credit_memo(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "cm-#{System.unique_integer([:positive])}",
          customer_id: customer.id,
          status: status,
          currency: currency,
          total_amount: total_amount
        },
        tenant: tenant.id
      )

    memo
  end
end
