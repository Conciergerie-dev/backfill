# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.RevenueCollectionTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Ledger.Reports.RevenueCollection
  alias Backfill.Ledger.Reports.UnsupportedCurrencyError
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Test.TenantRecords

  @start_date ~D[2026-01-01]
  @end_date ~D[2026-01-31]

  setup do
    tenant_id = Ecto.UUID.generate()
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    TenantRecords.insert_all(tenant_id, "tenants", [
      %{
        id: dump_uuid!(tenant_id),
        name: "Revenue Test",
        slug: "rev-#{System.unique_integer([:positive])}",
        functional_currency: "USD",
        currency_capability: "foreign_posting",
        inserted_at: now,
        updated_at: now
      }
    ])

    {:ok, tenant_id: tenant_id, now: now}
  end

  describe "generate/4" do
    test "returns empty report when no invoices or payments", %{tenant_id: tid} do
      report = RevenueCollection.generate(tid, @start_date, @end_date)

      assert report.tenant_id == tid
      assert report.start_date == @start_date
      assert report.end_date == @end_date
      assert report.reporting_currency == "USD"
      assert report.rows == []
      assert Decimal.eq?(report.total_expected, Decimal.new(0))
      assert Decimal.eq?(report.total_received, Decimal.new(0))
      assert Decimal.eq?(report.total_outstanding, Decimal.new(0))
      assert report.collection_rate == 0.0
      assert report.customer_count == 0
    end

    test "invoices only — expected revenue, zero received", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Acme Corp", "acme@example.com")

      insert_invoice!(tid, now, cust.id, "INV-001", ~D[2026-01-15], "1000.00")
      insert_invoice!(tid, now, cust.id, "INV-002", ~D[2026-01-20], "500.00")

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      assert length(report.rows) == 1
      row = hd(report.rows)
      assert row.customer_name == "Acme Corp"
      assert Decimal.eq?(row.total_invoiced, Decimal.new("1500.00"))
      assert Decimal.eq?(row.total_received, Decimal.new(0))
      assert Decimal.eq?(row.outstanding, Decimal.new("1500.00"))
      assert row.collection_rate == 0.0
      assert row.invoice_count == 2
      assert row.payment_count == 0
    end

    test "payments only — received revenue, zero expected", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Beta Inc", "beta@inc.com")

      insert_payment!(tid, now, cust.id, nil, "750.00", ~U[2026-01-10 12:00:00Z])

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      assert length(report.rows) == 1
      row = hd(report.rows)
      assert row.customer_name == "Beta Inc"
      assert Decimal.eq?(row.total_invoiced, Decimal.new(0))
      assert Decimal.eq?(row.total_received, Decimal.new("750.00"))
      assert row.invoice_count == 0
      assert row.payment_count == 1
    end

    test "fails closed instead of aggregating foreign native amounts", %{
      tenant_id: tid,
      now: now
    } do
      cust = insert_customer!(tid, now, "Mixed Currency Co", "mixed@example.com")

      insert_invoice!(tid, now, cust.id, "INV-USD", ~D[2026-01-10], "100.00")

      insert_invoice!(tid, now, cust.id, "INV-EUR", ~D[2026-01-11], "100.00", currency: "EUR")

      assert_raise UnsupportedCurrencyError, ~r/EUR/, fn ->
        RevenueCollection.generate(tid, @start_date, @end_date)
      end
    end

    test "uses posted functional values and retains native totals by currency", %{
      tenant_id: tid,
      now: now
    } do
      cust = insert_customer!(tid, now, "Valued Foreign Co", "valued@example.com")

      invoice =
        insert_invoice!(tid, now, cust.id, "INV-EUR", ~D[2026-01-11], "100.00", currency: "EUR")

      insert_functional_valuation!(tid, invoice.id, "invoice", "EUR", "100.00", "120.00")

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      assert report.reporting_currency == "USD"
      assert Decimal.equal?(report.total_expected, "120.00")
      assert Decimal.equal?(report.expected_by_currency["EUR"], "100.00")

      [row] = report.rows
      assert Decimal.equal?(row.total_invoiced, "120.00")
      assert Decimal.equal?(row.invoiced_by_currency["EUR"], "100.00")
    end

    test "matched invoice + payment — correct collection rate", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Full Pay Co", "full@pay.com")

      inv = insert_invoice!(tid, now, cust.id, "INV-100", ~D[2026-01-15], "1000.00")

      insert_payment!(
        tid,
        now,
        cust.id,
        inv.source_id,
        "1000.00",
        ~U[2026-01-15 10:00:00Z]
      )

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row = hd(report.rows)
      assert_in_delta row.collection_rate, 100.0, 0.01
      assert Decimal.eq?(row.outstanding, Decimal.new(0))
    end

    test "partial collection — rate < 100%", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Partial Co", "partial@co.com")

      inv = insert_invoice!(tid, now, cust.id, "INV-200", ~D[2026-01-10], "1000.00")

      insert_payment!(
        tid,
        now,
        cust.id,
        inv.source_id,
        "400.00",
        ~U[2026-01-12 10:00:00Z]
      )

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row = hd(report.rows)
      assert_in_delta row.collection_rate, 40.0, 0.01
      assert Decimal.eq?(row.outstanding, Decimal.new("600.00"))
    end

    test "over-collection — rate > 100%", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Over Co", "over@co.com")

      inv = insert_invoice!(tid, now, cust.id, "INV-300", ~D[2026-01-05], "500.00")

      # Paying more than invoiced (e.g., paying old invoices too)
      insert_payment!(
        tid,
        now,
        cust.id,
        inv.source_id,
        "800.00",
        ~U[2026-01-06 10:00:00Z]
      )

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row = hd(report.rows)
      assert row.collection_rate > 100.0
      assert Decimal.lt?(row.outstanding, Decimal.new(0))
    end

    test "multiple customers — correct grouping", %{tenant_id: tid, now: now} do
      cust_a = insert_customer!(tid, now, "Alpha Co", "alpha@co.com")
      cust_b = insert_customer!(tid, now, "Beta Co", "beta@co.com")

      inv_a = insert_invoice!(tid, now, cust_a.id, "INV-A1", ~D[2026-01-10], "1000.00")
      inv_b = insert_invoice!(tid, now, cust_b.id, "INV-B1", ~D[2026-01-15], "2000.00")

      insert_payment!(
        tid,
        now,
        cust_a.id,
        inv_a.source_id,
        "1000.00",
        ~U[2026-01-10 10:00:00Z]
      )

      insert_payment!(
        tid,
        now,
        cust_b.id,
        inv_b.source_id,
        "500.00",
        ~U[2026-01-20 10:00:00Z]
      )

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      assert report.customer_count == 2

      alpha = Enum.find(report.rows, &(&1.customer_name == "Alpha Co"))
      beta = Enum.find(report.rows, &(&1.customer_name == "Beta Co"))

      assert Decimal.eq?(alpha.total_invoiced, Decimal.new("1000.00"))
      assert Decimal.eq?(alpha.total_received, Decimal.new("1000.00"))
      assert Decimal.eq?(beta.total_invoiced, Decimal.new("2000.00"))
      assert Decimal.eq?(beta.total_received, Decimal.new("500.00"))
    end

    test "days-to-pay calculation — payment after due date", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Late Co", "late@co.com")

      # Due Jan 10, paid Jan 20 => 10 days to pay
      inv = insert_invoice!(tid, now, cust.id, "INV-DTP", ~D[2026-01-10], "1000.00")

      insert_payment!(
        tid,
        now,
        cust.id,
        inv.source_id,
        "1000.00",
        ~U[2026-01-20 10:00:00Z]
      )

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row = hd(report.rows)
      assert_in_delta row.avg_days_to_pay, 10.0, 0.01
    end

    test "on-time % — mix of early and late payments", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Mix Co", "mix@co.com")

      # Invoice 1: due Jan 15, paid Jan 14 (on time)
      inv1 = insert_invoice!(tid, now, cust.id, "INV-OT1", ~D[2026-01-15], "500.00")

      insert_payment!(
        tid,
        now,
        cust.id,
        inv1.source_id,
        "500.00",
        ~U[2026-01-14 10:00:00Z]
      )

      # Invoice 2: due Jan 10, paid Jan 20 (late)
      inv2 = insert_invoice!(tid, now, cust.id, "INV-OT2", ~D[2026-01-10], "500.00")

      insert_payment!(
        tid,
        now,
        cust.id,
        inv2.source_id,
        "500.00",
        ~U[2026-01-20 10:00:00Z]
      )

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row = hd(report.rows)
      # 1 of 2 on time = 50%
      assert_in_delta row.on_time_pct, 50.0, 0.01
    end

    test "payments without invoice links — excluded from days-to-pay/on-time", %{
      tenant_id: tid,
      now: now
    } do
      cust = insert_customer!(tid, now, "NoLink Co", "nolink@co.com")

      insert_invoice!(tid, now, cust.id, "INV-NL", ~D[2026-01-10], "1000.00")

      # Payment without invoice_id
      insert_payment!(tid, now, cust.id, nil, "1000.00", ~U[2026-01-20 10:00:00Z])

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row = hd(report.rows)
      # Received amount is still counted
      assert Decimal.eq?(row.total_received, Decimal.new("1000.00"))
      # But no days-to-pay or on-time data
      assert row.avg_days_to_pay == nil
      assert row.on_time_pct == nil
    end

    test "summary totals match sum of rows", %{tenant_id: tid, now: now} do
      cust_a = insert_customer!(tid, now, "Sum A", "a@sum.com")
      cust_b = insert_customer!(tid, now, "Sum B", "b@sum.com")

      insert_invoice!(tid, now, cust_a.id, "INV-S1", ~D[2026-01-10], "1000.00")
      insert_invoice!(tid, now, cust_b.id, "INV-S2", ~D[2026-01-15], "2000.00")

      insert_payment!(tid, now, cust_a.id, nil, "500.00", ~U[2026-01-12 10:00:00Z])
      insert_payment!(tid, now, cust_b.id, nil, "1500.00", ~U[2026-01-18 10:00:00Z])

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row_invoiced =
        Enum.reduce(report.rows, Decimal.new(0), &Decimal.add(&1.total_invoiced, &2))

      row_received =
        Enum.reduce(report.rows, Decimal.new(0), &Decimal.add(&1.total_received, &2))

      assert Decimal.eq?(report.total_expected, row_invoiced)
      assert Decimal.eq?(report.total_received, row_received)

      assert Decimal.eq?(
               report.total_outstanding,
               Decimal.sub(report.total_expected, report.total_received)
             )
    end

    test "sort by total_invoiced descending (default)", %{tenant_id: tid, now: now} do
      cust_a = insert_customer!(tid, now, "Small Co", "small@co.com")
      cust_b = insert_customer!(tid, now, "Big Co", "big@co.com")

      insert_invoice!(tid, now, cust_a.id, "INV-SM", ~D[2026-01-10], "100.00")
      insert_invoice!(tid, now, cust_b.id, "INV-BG", ~D[2026-01-10], "5000.00")

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      names = Enum.map(report.rows, & &1.customer_name)
      assert names == ["Big Co", "Small Co"]
      assert report.sort_by == :total_invoiced
      assert report.sort_dir == :desc
    end

    test "sort by collection_rate ascending", %{tenant_id: tid, now: now} do
      cust_a = insert_customer!(tid, now, "Good Payer", "good@co.com")
      cust_b = insert_customer!(tid, now, "Bad Payer", "bad@co.com")

      inv_a = insert_invoice!(tid, now, cust_a.id, "INV-GP", ~D[2026-01-10], "1000.00")
      inv_b = insert_invoice!(tid, now, cust_b.id, "INV-BP", ~D[2026-01-10], "1000.00")

      insert_payment!(
        tid,
        now,
        cust_a.id,
        inv_a.source_id,
        "900.00",
        ~U[2026-01-12 10:00:00Z]
      )

      insert_payment!(
        tid,
        now,
        cust_b.id,
        inv_b.source_id,
        "100.00",
        ~U[2026-01-12 10:00:00Z]
      )

      report =
        RevenueCollection.generate(tid, @start_date, @end_date,
          sort_by: :collection_rate,
          sort_dir: :asc
        )

      names = Enum.map(report.rows, & &1.customer_name)
      assert names == ["Bad Payer", "Good Payer"]
    end

    test "date range filtering — excludes out-of-range invoices/payments", %{
      tenant_id: tid,
      now: now
    } do
      cust = insert_customer!(tid, now, "Range Co", "range@co.com")

      # Inside range
      insert_invoice!(tid, now, cust.id, "INV-IN", ~D[2026-01-15], "1000.00")
      # Outside range (Feb)
      insert_invoice!(tid, now, cust.id, "INV-OUT", ~D[2026-02-15], "2000.00")

      # Inside range
      insert_payment!(tid, now, cust.id, nil, "500.00", ~U[2026-01-20 10:00:00Z])
      # Outside range (Feb)
      insert_payment!(tid, now, cust.id, nil, "800.00", ~U[2026-02-05 10:00:00Z])

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row = hd(report.rows)
      assert Decimal.eq?(row.total_invoiced, Decimal.new("1000.00"))
      assert Decimal.eq?(row.total_received, Decimal.new("500.00"))
    end

    test "payments with customer UUID are matched to customer", %{
      tenant_id: tid,
      now: now
    } do
      cust = insert_customer!(tid, now, "Named Co", "named@co.com")

      # customer_id is now a UUID foreign key — resolved at ingest time
      insert_payment!(tid, now, cust.id, nil, "500.00", ~U[2026-01-15 10:00:00Z])
      insert_payment!(tid, now, cust.id, nil, "300.00", ~U[2026-01-16 10:00:00Z])

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      named = Enum.find(report.rows, &(&1.customer_name == "Named Co"))
      assert named != nil
      assert Decimal.eq?(named.total_received, Decimal.new("800.00"))
      assert named.payment_count == 2
    end

    test "nil effective_date invoices excluded", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Nil Date Co", "nil@co.com")

      # This invoice has no effective_date — should be excluded
      insert_invoice!(tid, now, cust.id, "INV-NIL", nil, "1000.00")
      # This one has a valid date
      insert_invoice!(tid, now, cust.id, "INV-OK", ~D[2026-01-15], "500.00")

      report = RevenueCollection.generate(tid, @start_date, @end_date)

      row = hd(report.rows)
      assert Decimal.eq?(row.total_invoiced, Decimal.new("500.00"))
      assert row.invoice_count == 1
    end
  end

  # --- Helpers ---

  defp dump_uuid!(uuid), do: Ecto.UUID.dump!(uuid)

  defp insert_customer!(tenant_id, now, name, email) do
    id = Ecto.UUID.generate()
    source_id = "cust-#{System.unique_integer([:positive])}"

    TenantRecords.insert_all(tenant_id, "finance_customers", [
      %{
        id: dump_uuid!(id),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: source_id,
        name: name,
        email: email,
        tax_ids: [],
        metadata: %{},
        source_metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])

    %{id: id, name: name, email: email, source_id: source_id}
  end

  defp insert_invoice!(
         tenant_id,
         now,
         customer_id,
         doc_number,
         effective_date,
         total_amount,
         opts \\ []
       ) do
    id = Ecto.UUID.generate()
    source_id = "inv-#{System.unique_integer([:positive])}"

    TenantRecords.insert_all(tenant_id, "finance_invoices", [
      %{
        id: dump_uuid!(id),
        tenant_id: dump_uuid!(tenant_id),
        customer_id: if(customer_id, do: dump_uuid!(customer_id)),
        source_system: "test",
        source_id: source_id,
        document_type: "finance.invoice",
        document_number: doc_number,
        document_date: effective_date || ~D[2026-01-01],
        effective_date: effective_date,
        approval_status: "approved",
        payment_status: "unpaid",
        currency: Keyword.get(opts, :currency, "USD"),
        total_amount: Decimal.new(total_amount),
        balance_due: Decimal.new(total_amount),
        metadata: %{},
        tax_details: [],
        discount_details: [],
        source_metadata: %{},
        shipping_details: %{},
        inserted_at: now,
        updated_at: now
      }
    ])

    %{id: id, source_id: source_id}
  end

  defp insert_payment!(tenant_id, now, customer_id, invoice_id, amount, occurred_at, opts \\ []) do
    id = Ecto.UUID.generate()

    TenantRecords.insert_all(tenant_id, "finance_payments", [
      %{
        id: dump_uuid!(id),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: "pay-#{System.unique_integer([:positive])}",
        amount: Decimal.new(amount),
        currency: Keyword.get(opts, :currency, "USD"),
        status: "succeeded",
        customer_id: if(customer_id, do: dump_uuid!(customer_id)),
        invoice_id: invoice_id,
        occurred_at: occurred_at,
        fee_details: [],
        payment_method_details: %{},
        source_metadata: %{},
        metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])

    %{id: id}
  end

  defp insert_functional_valuation!(
         tenant_id,
         document_id,
         document_type,
         currency,
         native_amount,
         functional_amount
       ) do
    version =
      CanonicalVersion
      |> Ash.Changeset.for_create(:create, %{
        id: Ecto.UUID.generate(),
        tenant_id: tenant_id,
        document_id: document_id,
        document_type: document_type,
        currency: currency,
        total_amount: Decimal.new(native_amount),
        document_date: ~D[2026-01-11],
        recorded_at: DateTime.utc_now(),
        payload_hash: "valuation-#{document_id}",
        payload: %{},
        latest: true,
        status: :posted
      })
      |> Ash.create!(authorize?: false, tenant: tenant_id)

    {:ok, debit_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant_id,
          source_system: "test",
          source_id: "valuation-debit-#{document_id}",
          name: "Valuation Debit",
          type: "asset",
          active: true
        },
        tenant: tenant_id,
        authorize?: false
      )

    {:ok, credit_account} =
      Ledger.create_canonical_account(
        %{
          tenant_id: tenant_id,
          source_system: "test",
          source_id: "valuation-credit-#{document_id}",
          name: "Valuation Credit",
          type: "revenue",
          active: true
        },
        tenant: tenant_id,
        authorize?: false
      )

    line_base = %{
      tenant_id: tenant_id,
      transaction_currency: currency,
      functional_currency: "USD",
      exchange_rate: Decimal.new("1.20"),
      exchange_rate_date: ~D[2026-01-11],
      exchange_rate_source: "manual",
      source_version_id: version.id,
      valuation_basis: :current
    }

    Ledger.create_journal_entry!(
      %{
        tenant_id: tenant_id,
        entry_date: ~D[2026-01-11],
        status: :posted,
        currency: currency,
        primary_transaction_currency: currency,
        functional_currency: "USD",
        currency_conversion_status: :complete,
        currency_schema_version: 1,
        rate_date: ~D[2026-01-11],
        rate_provenance: %{"source" => "manual"},
        canonical_document_version_id: version.id,
        canonical_document_id: document_id,
        lines: [
          Map.merge(line_base, %{
            line_number: 1,
            account_id: debit_account.id,
            debit_amount: Decimal.new(native_amount),
            transaction_debit_amount: Decimal.new(native_amount),
            functional_debit_amount: Decimal.new(functional_amount)
          }),
          Map.merge(line_base, %{
            line_number: 2,
            account_id: credit_account.id,
            credit_amount: Decimal.new(native_amount),
            transaction_credit_amount: Decimal.new(native_amount),
            functional_credit_amount: Decimal.new(functional_amount)
          })
        ]
      },
      tenant: tenant_id,
      authorize?: false
    )
  end
end
