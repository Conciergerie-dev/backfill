# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.GlPostingCurrencyMatrixTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Finance

  alias Backfill.Policies.{
    BankTransferPack,
    BillPaymentPack,
    CreditMemoPack,
    CurrencyValuation,
    DepositPack,
    ExpensePack,
    InvoicePack,
    PaymentPack,
    SalesReceiptPack,
    VendorBillPack
  }

  alias Backfill.Resources.CanonicalVersion

  import Backfill.TenantsFixtures

  @posting_packs [
    {:invoice, InvoicePack},
    {:expense, ExpensePack},
    {:payment, PaymentPack},
    {:bill_payment, BillPaymentPack},
    {:sales_receipt, SalesReceiptPack},
    {:vendor_bill, VendorBillPack},
    {:bank_transfer, BankTransferPack},
    {:credit_memo, CreditMemoPack},
    {:deposit, DepositPack}
  ]

  @currency_scenarios [
    {"USD", "100.00", "1", "100.00"},
    {"EUR", "100.00", "1.20", "120.00"},
    {"JPY", "100", "0.0067", "0.67"},
    {"KWD", "100.000", "3.25", "325.00"}
  ]

  setup do
    tenant = tenant_fixture(%{functional_currency: "USD"})
    Repo.put_tenant(tenant.id)

    tenant = %{tenant | currency_capability: :foreign_posting}
    accounts = account_map()

    rates =
      @currency_scenarios
      |> Enum.reject(fn {currency, _amount, _rate, _carrying} -> currency == "USD" end)
      |> Map.new(fn {currency, _amount, rate, _carrying} ->
        quote = rate!(tenant.id, currency, rate)
        {currency, quote.id}
      end)

    config = %{
      tenant_id: tenant.id,
      functional_currency: tenant.functional_currency,
      account_map: accounts
    }

    {:ok, tenant: tenant, accounts: accounts, config: config, rates: rates}
  end

  test "all GL-posting policy packs value and balance functional, 2-decimal, JPY, and KWD",
       %{tenant: tenant, accounts: accounts, config: config, rates: rates} do
    for {resource, pack} <- @posting_packs,
        {currency, amount, rate, carrying} <- @currency_scenarios do
      version = version(resource, tenant, accounts, currency, amount, rate, carrying)

      assert {:ok, policy} = pack.execute(version, config),
             "#{resource} did not produce a policy result for #{currency}"

      assert {:ok, valued} =
               CurrencyValuation.value(tenant, version, policy.entry, policy.lines),
             "#{resource} did not value successfully for #{currency}"

      assert Decimal.equal?(sum(valued.lines, :functional_debit_amount), carrying),
             "#{resource} functional debits were not exact for #{currency}"

      assert Decimal.equal?(sum(valued.lines, :functional_credit_amount), carrying),
             "#{resource} functional credits were not exact for #{currency}"

      assert Enum.all?(valued.lines, fn line ->
               is_binary(line.transaction_currency) and is_binary(line.functional_currency) and
                 not is_nil(line.exchange_rate) and is_binary(line.exchange_rate_source)
             end),
             "#{resource} omitted line currency provenance for #{currency}"

      if currency == "USD" do
        assert valued.entry.currency_conversion_status == :not_required
        assert valued.entry.rate_provenance.lookup_method == :not_required
      else
        assert valued.entry.currency_conversion_status == :complete
        assert Map.fetch!(rates, currency) in valued.entry.rate_provenance.rate_record_ids
      end
    end
  end

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  defp version(resource, tenant, accounts, currency, amount, rate, carrying) do
    payload =
      case resource do
        :invoice ->
          %{"customer" => %{"name" => "Matrix Customer"}}

        :expense ->
          %{
            "expense_account_id" => accounts["expense"].id,
            "payment_account_id" => accounts["cash"].id,
            "expense_date" => "2026-07-10"
          }

        :payment ->
          %{
            "customer_name" => "Matrix Customer",
            "payment_method" => "bank_transfer",
            "allocations" => [allocation(:ar, currency, amount, rate, carrying)]
          }

        :bill_payment ->
          %{
            "vendor_name" => "Matrix Vendor",
            "payment_method" => "bank_transfer",
            "allocations" => [allocation(:ap, currency, amount, rate, carrying)]
          }

        :sales_receipt ->
          %{"customer_name" => "Matrix Customer"}

        :vendor_bill ->
          %{"vendor_name" => "Matrix Vendor"}

        :bank_transfer ->
          %{
            "amount" => amount,
            "currency" => currency,
            "from_account_id" => accounts["cash"].id,
            "to_account_id" => accounts["bank"].id,
            "transfer_date" => "2026-07-10"
          }

        :credit_memo ->
          %{"customer_name" => "Matrix Customer"}

        :deposit ->
          %{
            "deposit_date" => "2026-07-10",
            "deposit_to_account_id" => accounts["cash"].id,
            "line_items" => [
              %{
                "source_document_type" => "other",
                "account_id" => accounts["revenue"].id,
                "description" => "Matrix deposit",
                "amount" => amount,
                "line_ref" => "matrix-line"
              }
            ]
          }
      end

    %CanonicalVersion{
      id: Ash.UUID.generate(),
      tenant_id: tenant.id,
      document_type: Atom.to_string(resource),
      currency: currency,
      total_amount: Decimal.new(amount),
      document_date: ~D[2026-07-10],
      payload: payload,
      lines: nil
    }
  end

  defp allocation(kind, currency, amount, rate, carrying) do
    document_key = if kind == :ar, do: "invoice_id", else: "bill_id"

    %{
      "allocation_id" => "matrix-#{kind}-#{currency}",
      document_key => "matrix-document-#{currency}",
      "amount" => amount,
      "document_amount" => amount,
      "document_currency" => currency,
      "settlement_amount" => amount,
      "settlement_currency" => currency,
      "original_document_amount" => amount,
      "original_functional_carrying_amount" => carrying,
      "previously_applied_document_amount" => "0",
      "previously_relieved_functional_amount" => "0",
      "historical_rate" => rate,
      "historical_rate_date" => "2026-07-10",
      "historical_rate_source" => "original_document_posting",
      "historical_rate_metadata" => %{"canonical_version_id" => "matrix-original"},
      "final_allocation" => true
    }
  end

  defp account_map do
    ~w(
      ap ar bank cash discount expense inventory realized_fx_gain realized_fx_loss
      refund_expense revenue shipping_cost shipping_income tax
    )
    |> Map.new(fn slot -> {slot, %{id: Ash.UUID.generate(), code: nil}} end)
  end

  defp sum(lines, field) do
    Enum.reduce(lines, Decimal.new(0), fn line, total ->
      Decimal.add(total, Map.get(line, field) || Decimal.new(0))
    end)
  end

  defp rate!(tenant_id, from_currency, rate) do
    Finance.create_exchange_rate!(
      %{
        tenant_id: tenant_id,
        rate_date: ~D[2026-07-10],
        from_currency: from_currency,
        to_currency: "USD",
        rate: Decimal.new(rate),
        source: "manual",
        source_reference: "gl-posting-matrix-#{from_currency}-USD",
        observed_at: DateTime.utc_now()
      },
      authorize?: false,
      tenant: tenant_id
    )
  end
end
