# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.SettlementPolicyTest do
  use Backfill.DataCase

  alias Backfill.Domains.Finance
  alias Backfill.Finance.SettlementAllocation
  alias Backfill.Policies.{BillPaymentPack, CurrencyValuation, PaymentPack}
  alias Backfill.Resources.CanonicalVersion

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture(%{functional_currency: "USD"})
    tenant = %{tenant | currency_capability: :foreign_posting}

    Repo.put_tenant(tenant.id)
    {:ok, tenant: tenant}
  end

  test "AR settlement values cash currently, relieves historical carrying, and credits gain", %{
    tenant: tenant
  } do
    rate!(tenant.id, "EUR", "USD", "1.20")
    {config, accounts} = config(tenant)

    version =
      version("payment", "EUR", "1000.00", [
        allocation("invoice_id", "inv-1", "EUR", "1000.00", "1100.00", true)
      ])

    assert {:ok, policy} = PaymentPack.execute(version, config)
    assert {:ok, valued} = CurrencyValuation.value(tenant, version, policy.entry, policy.lines)

    assert_amount(valued.lines, accounts.cash, :functional_debit_amount, "1200.00")
    assert_amount(valued.lines, accounts.ar, :functional_credit_amount, "1100.00")
    assert_amount(valued.lines, accounts.realized_fx_gain, :functional_credit_amount, "100.00")

    residual = Enum.find(valued.lines, &(&1.account_id == accounts.realized_fx_gain))
    snapshot = residual.metadata.settlement_allocation
    assert Decimal.equal?(snapshot.settlement_functional_amount, "1200.00")
    assert Decimal.equal?(snapshot.relieved_functional_amount, "1100.00")
    assert Decimal.equal?(snapshot.realized_fx_amount, "100.00")
    assert snapshot.settlement_rate_source == "manual"
  end

  test "snapshot settlement uses the payment's explicit deposit account", %{tenant: tenant} do
    rate!(tenant.id, "EUR", "USD", "1.20")
    {config, accounts} = config(tenant)
    deposit_account_id = Ash.UUID.generate()

    version =
      version("payment", "EUR", "1000.00", [
        allocation("invoice_id", "inv-deposit", "EUR", "1000.00", "1100.00", true)
      ])

    version = put_in(version.payload["deposit_account_id"], deposit_account_id)

    assert {:ok, policy} = PaymentPack.execute(version, config)
    assert Enum.any?(policy.lines, &(&1.account_id == deposit_account_id))
    refute Enum.any?(policy.lines, &(&1.account_id == accounts.cash))
  end

  test "snapshot allocations must equal the payment total", %{tenant: tenant} do
    rate!(tenant.id, "EUR", "USD", "1.20")
    {config, _accounts} = config(tenant)

    version =
      version("payment", "EUR", "100.00", [
        allocation("invoice_id", "inv-short", "EUR", "80.00", "88.00", true)
      ])

    assert {:error,
            %{
              type: :settlement_allocation_total_mismatch,
              payment_total: "100.00",
              allocation_total: "80.00"
            }} = PaymentPack.execute(version, config)
  end

  test "foreign settlements cannot use legacy allocations", %{tenant: tenant} do
    {config, _accounts} = config(tenant)
    version = version("payment", "EUR", "100.00", [])

    assert {:error, %{type: :foreign_settlement_requires_valuation_snapshots}} =
             PaymentPack.execute(version, config)
  end

  test "AP settlement posts a loss when settlement cash exceeds historical carrying", %{
    tenant: tenant
  } do
    rate!(tenant.id, "EUR", "USD", "1.20")
    {config, accounts} = config(tenant)

    version =
      version("bill_payment", "EUR", "1000.00", [
        allocation("bill_id", "bill-1", "EUR", "1000.00", "1100.00", true)
      ])

    assert {:ok, policy} = BillPaymentPack.execute(version, config)
    assert {:ok, valued} = CurrencyValuation.value(tenant, version, policy.entry, policy.lines)

    assert_amount(valued.lines, accounts.ap, :functional_debit_amount, "1100.00")
    assert_amount(valued.lines, accounts.cash, :functional_credit_amount, "1200.00")
    assert_amount(valued.lines, accounts.realized_fx_loss, :functional_debit_amount, "100.00")
  end

  test "AR loss and AP gain use the opposite explicit slots", %{tenant: tenant} do
    rate!(tenant.id, "EUR", "USD", "1.00")
    {config, accounts} = config(tenant)

    payment =
      version("payment", "EUR", "1000.00", [
        allocation("invoice_id", "inv-loss", "EUR", "1000.00", "1100.00", true)
      ])

    bill_payment =
      version("bill_payment", "EUR", "1000.00", [
        allocation("bill_id", "bill-gain", "EUR", "1000.00", "1100.00", true)
      ])

    {:ok, ar_policy} = PaymentPack.execute(payment, config)
    {:ok, ar_valued} = CurrencyValuation.value(tenant, payment, ar_policy.entry, ar_policy.lines)
    assert_amount(ar_valued.lines, accounts.realized_fx_loss, :functional_debit_amount, "100.00")

    {:ok, ap_policy} = BillPaymentPack.execute(bill_payment, config)

    {:ok, ap_valued} =
      CurrencyValuation.value(tenant, bill_payment, ap_policy.entry, ap_policy.lines)

    assert_amount(ap_valued.lines, accounts.realized_fx_gain, :functional_credit_amount, "100.00")
  end

  test "partial allocations converge exactly on the original functional carrying amount", %{
    tenant: tenant
  } do
    rate!(tenant.id, "EUR", "USD", "1.00")

    context = %{
      tenant_id: tenant.id,
      functional_currency: "USD",
      settlement_currency: "EUR",
      settlement_date: ~D[2026-07-10],
      canonical_version_id: Ash.UUID.generate(),
      document_id_field: :invoice_id
    }

    first =
      allocation("invoice_id", "inv-partial", "EUR", "3.00", "10.00", false)
      |> Map.merge(%{"amount" => "1.00", "document_amount" => "1.00"})

    second =
      first
      |> Map.merge(%{
        "allocation_id" => "partial-2",
        "previously_applied_document_amount" => "1.00",
        "previously_relieved_functional_amount" => "3.33"
      })

    final =
      first
      |> Map.merge(%{
        "allocation_id" => "partial-3",
        "previously_applied_document_amount" => "2.00",
        "previously_relieved_functional_amount" => "6.66",
        "final_allocation" => true
      })

    {:ok, first_snapshot} =
      SettlementAllocation.build(:ar, first, Map.put(context, :allocation_index, 1))

    {:ok, second_snapshot} =
      SettlementAllocation.build(:ar, second, Map.put(context, :allocation_index, 2))

    {:ok, final_snapshot} =
      SettlementAllocation.build(:ar, final, Map.put(context, :allocation_index, 3))

    assert Decimal.equal?(first_snapshot.relieved_functional_amount, "3.33")
    assert Decimal.equal?(second_snapshot.relieved_functional_amount, "3.33")
    assert Decimal.equal?(final_snapshot.relieved_functional_amount, "3.34")

    total =
      [first_snapshot, second_snapshot, final_snapshot]
      |> Enum.map(& &1.relieved_functional_amount)
      |> Enum.reduce(Decimal.new(0), &Decimal.add/2)

    assert Decimal.equal?(total, "10.00")
  end

  test "cross-currency applications require and preserve both applied amounts", %{
    tenant: tenant
  } do
    rate!(tenant.id, "GBP", "USD", "1.50")
    {config, accounts} = config(tenant)

    allocation =
      allocation("invoice_id", "inv-cross", "EUR", "1000.00", "1100.00", true)
      |> Map.merge(%{
        "settlement_amount" => "800.00",
        "settlement_currency" => "GBP"
      })

    version = version("payment", "GBP", "800.00", [allocation])
    {:ok, policy} = PaymentPack.execute(version, config)
    {:ok, valued} = CurrencyValuation.value(tenant, version, policy.entry, policy.lines)

    cash = Enum.find(valued.lines, &(&1.account_id == accounts.cash))
    ar = Enum.find(valued.lines, &(&1.account_id == accounts.ar))
    assert cash.transaction_currency == "GBP"
    assert Decimal.equal?(cash.transaction_debit_amount, "800.00")
    assert ar.transaction_currency == "EUR"
    assert Decimal.equal?(ar.transaction_credit_amount, "1000.00")
    assert_amount(valued.lines, accounts.realized_fx_gain, :functional_credit_amount, "100.00")

    missing_settlement_amount = Map.delete(allocation, "settlement_amount")

    assert {:error, %{type: :invalid_settlement_allocation, field: :settlement_amount}} =
             SettlementAllocation.build(:ar, missing_settlement_amount, %{
               tenant_id: tenant.id,
               functional_currency: "USD",
               settlement_currency: "GBP",
               settlement_date: ~D[2026-07-10],
               canonical_version_id: version.id,
               allocation_index: 1,
               document_id_field: :invoice_id
             })
  end

  test "operational differences post to explicit accounts instead of realized FX", %{
    tenant: tenant
  } do
    {config, accounts} = config(tenant)

    scenarios = [
      {:ar, "discount", "900.00", "debit", "100.00"},
      {:ar, "write_off", "900.00", "debit", "100.00"},
      {:ar, "refund", "900.00", "debit", "100.00"},
      {:ar, "overpayment", "1200.00", "credit", "200.00"},
      {:ap, "fee", "1020.00", "debit", "20.00"}
    ]

    Enum.each(scenarios, fn {kind, type, settlement_amount, side, adjustment_amount} ->
      adjustment_account_id = Ash.UUID.generate()
      document_key = if kind == :ar, do: "invoice_id", else: "bill_id"
      document_type = if kind == :ar, do: "payment", else: "bill_payment"

      snapshot =
        allocation(document_key, "#{type}-document", "USD", "1000.00", "1000.00", true)
        |> Map.merge(%{
          "settlement_amount" => settlement_amount,
          "operational_adjustments" => [
            %{
              "type" => type,
              "account_id" => adjustment_account_id,
              "side" => side,
              "transaction_amount" => adjustment_amount,
              "transaction_currency" => "USD",
              "functional_amount" => adjustment_amount,
              "exchange_rate" => "1",
              "exchange_rate_date" => "2026-07-10",
              "exchange_rate_source" => "settlement_terms"
            }
          ]
        })

      canonical_version = version(document_type, "USD", settlement_amount, [snapshot])

      {:ok, policy} =
        if kind == :ar,
          do: PaymentPack.execute(canonical_version, config),
          else: BillPaymentPack.execute(canonical_version, config)

      {:ok, valued} =
        CurrencyValuation.value(tenant, canonical_version, policy.entry, policy.lines)

      adjustment_line = Enum.find(valued.lines, &(&1.account_id == adjustment_account_id))
      field = if side == "debit", do: :functional_debit_amount, else: :functional_credit_amount
      assert Decimal.equal?(Map.fetch!(adjustment_line, field), adjustment_amount)
      refute Enum.any?(valued.lines, &(&1.account_id == accounts.realized_fx_gain))
      refute Enum.any?(valued.lines, &(&1.account_id == accounts.realized_fx_loss))

      assert get_in(adjustment_line.metadata, [:operational_adjustment, :type]) ==
               String.to_existing_atom(type)
    end)
  end

  test "uses ISO exponents for JPY settlement into a non-USD KWD functional ledger" do
    tenant = tenant_fixture(%{functional_currency: "KWD"})
    tenant = %{tenant | currency_capability: :foreign_posting}
    Repo.put_tenant(tenant.id)
    rate!(tenant.id, "JPY", "KWD", "0.0025")
    {config, accounts} = config(tenant)

    canonical_version =
      version("payment", "JPY", "1000", [
        allocation("invoice_id", "inv-jpy", "JPY", "1000", "2.000", true)
      ])

    {:ok, policy} = PaymentPack.execute(canonical_version, config)
    {:ok, valued} = CurrencyValuation.value(tenant, canonical_version, policy.entry, policy.lines)

    assert_amount(valued.lines, accounts.cash, :functional_debit_amount, "2.500")
    assert_amount(valued.lines, accounts.ar, :functional_credit_amount, "2.000")
    assert_amount(valued.lines, accounts.realized_fx_gain, :functional_credit_amount, "0.500")
  end

  defp allocation(document_key, document_id, currency, original_amount, carrying, final?) do
    %{
      "allocation_id" => "allocation-#{document_id}",
      document_key => document_id,
      "amount" => original_amount,
      "document_amount" => original_amount,
      "document_currency" => currency,
      "settlement_amount" => original_amount,
      "settlement_currency" => currency,
      "original_document_amount" => original_amount,
      "original_functional_carrying_amount" => carrying,
      "previously_applied_document_amount" => "0",
      "previously_relieved_functional_amount" => "0",
      "historical_rate" => Decimal.div(Decimal.new(carrying), Decimal.new(original_amount)),
      "historical_rate_date" => "2026-06-10",
      "historical_rate_source" => "original_document_posting",
      "historical_rate_metadata" => %{"canonical_version_id" => "original-version"},
      "final_allocation" => final?
    }
  end

  defp version(type, currency, amount, allocations) do
    payload = %{
      "allocations" => allocations,
      "payment_method" => "bank_transfer",
      "customer_name" => "Customer",
      "vendor_name" => "Vendor"
    }

    %CanonicalVersion{
      id: Ash.UUID.generate(),
      document_type: type,
      currency: currency,
      total_amount: Decimal.new(amount),
      document_date: ~D[2026-07-10],
      payload: payload
    }
  end

  defp config(tenant) do
    accounts = %{
      cash: Ash.UUID.generate(),
      ar: Ash.UUID.generate(),
      ap: Ash.UUID.generate(),
      realized_fx_gain: Ash.UUID.generate(),
      realized_fx_loss: Ash.UUID.generate()
    }

    account_map =
      Map.new(accounts, fn {slot, id} -> {Atom.to_string(slot), %{id: id, code: nil}} end)

    {%{
       tenant_id: tenant.id,
       functional_currency: tenant.functional_currency,
       account_map: account_map
     }, accounts}
  end

  defp assert_amount(lines, account_id, field, expected) do
    line = Enum.find(lines, &(&1.account_id == account_id))
    assert Decimal.equal?(Map.fetch!(line, field), expected)
  end

  defp rate!(tenant_id, from_currency, to_currency, rate) do
    Finance.create_exchange_rate!(
      %{
        tenant_id: tenant_id,
        rate_date: ~D[2026-07-10],
        from_currency: from_currency,
        to_currency: to_currency,
        rate: Decimal.new(rate),
        source: "manual",
        source_reference: "settlement-#{from_currency}-#{to_currency}",
        observed_at: DateTime.utc_now()
      },
      authorize?: false,
      tenant: tenant_id
    )
  end
end
