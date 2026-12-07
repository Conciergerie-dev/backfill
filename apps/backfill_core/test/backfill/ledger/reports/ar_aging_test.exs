# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.ArAgingTest do
  use Backfill.DataCase, async: false

  alias Backfill.Ledger.Reports.ArAging
  alias Backfill.Repo

  @as_of ~D[2026-01-31]

  setup do
    tenant_id = Backfill.TenantsFixtures.tenant_fixture().id
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    Repo.put_tenant(tenant_id)

    {:ok, tenant_id: tenant_id, now: now}
  end

  describe "generate/3" do
    test "returns empty report when no open invoices", %{tenant_id: tid} do
      report = ArAging.generate(tid, @as_of)

      assert report.tenant_id == tid
      assert report.as_of_date == @as_of
      assert report.rows == []
      assert Decimal.eq?(report.total_outstanding, Decimal.new(0))
      assert Decimal.eq?(report.total_overdue, Decimal.new(0))
      assert report.customer_count == 0
      assert report.historical_complete?
      assert report.legacy_document_count == 0
      assert report.weighted_avg_days_outstanding == 0.0
    end

    test "assigns invoices to correct aging buckets based on effective_date", %{
      tenant_id: tid,
      now: now
    } do
      cust = insert_customer!(tid, now, "Acme Corp", "acme@example.com")

      # Current: due Feb 15 (after as_of Jan 31)
      insert_invoice!(tid, now, cust.id, "INV-001", ~D[2026-01-15], ~D[2026-02-15], "100.00")
      # 1-30 days: due Jan 10 (21 days past due)
      insert_invoice!(tid, now, cust.id, "INV-002", ~D[2025-12-10], ~D[2026-01-10], "200.00")
      # 31-60 days: due Dec 15 (47 days past due)
      insert_invoice!(tid, now, cust.id, "INV-003", ~D[2025-12-01], ~D[2025-12-15], "300.00")
      # 61-90 days: due Nov 10 (82 days past due)
      insert_invoice!(tid, now, cust.id, "INV-004", ~D[2025-11-01], ~D[2025-11-10], "400.00")
      # 90+ days: due Oct 1 (122 days past due)
      insert_invoice!(tid, now, cust.id, "INV-005", ~D[2025-09-15], ~D[2025-10-01], "500.00")

      report = ArAging.generate(tid, @as_of)

      assert length(report.rows) == 1
      row = hd(report.rows)

      assert Decimal.eq?(row.current, Decimal.new("100.00"))
      assert Decimal.eq?(row.days_1_30, Decimal.new("200.00"))
      assert Decimal.eq?(row.days_31_60, Decimal.new("300.00"))
      assert Decimal.eq?(row.days_61_90, Decimal.new("400.00"))
      assert Decimal.eq?(row.days_90_plus, Decimal.new("500.00"))
      assert Decimal.eq?(row.total, Decimal.new("1500.00"))
    end

    test "uses effective_date (not document_date) for aging", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Test Co", "test@co.com")

      # document_date is old, but effective_date is in the future => current
      insert_invoice!(tid, now, cust.id, "INV-A", ~D[2025-10-01], ~D[2026-02-28], "100.00")

      report = ArAging.generate(tid, @as_of)
      row = hd(report.rows)

      assert Decimal.eq?(row.current, Decimal.new("100.00"))
      assert Decimal.eq?(row.days_1_30, Decimal.new(0))
    end

    test "uses balance_due (not total_amount) for partially paid invoices", %{
      tenant_id: tid,
      now: now
    } do
      cust = insert_customer!(tid, now, "Partial Inc", "partial@inc.com")

      # Total $1000, but only $250 remains unpaid
      insert_invoice!(tid, now, cust.id, "INV-P", ~D[2026-01-01], ~D[2026-01-15], "250.00",
        total_amount: "1000.00",
        status: "partially_paid"
      )

      report = ArAging.generate(tid, @as_of)
      row = hd(report.rows)

      assert Decimal.eq?(row.days_1_30, Decimal.new("250.00"))
      assert Decimal.eq?(row.total, Decimal.new("250.00"))
    end

    test "excludes paid, void, and draft invoices", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Filter Co", "filter@co.com")

      # Only open invoices should appear
      insert_invoice!(tid, now, cust.id, "INV-OPEN", ~D[2026-01-01], ~D[2026-01-15], "100.00",
        status: "open"
      )

      insert_invoice!(tid, now, cust.id, "INV-PAID", ~D[2026-01-01], ~D[2026-01-15], "200.00",
        status: "paid"
      )

      insert_invoice!(tid, now, cust.id, "INV-DRAFT", ~D[2026-01-01], ~D[2026-01-15], "300.00",
        status: "draft"
      )

      report = ArAging.generate(tid, @as_of)

      assert length(report.rows) == 1
      row = hd(report.rows)
      assert Decimal.eq?(row.total, Decimal.new("100.00"))
      refute report.historical_complete?
      assert report.legacy_document_count == 3
    end

    test "groups invoices by customer correctly", %{tenant_id: tid, now: now} do
      cust_a = insert_customer!(tid, now, "Alpha Co", "alpha@co.com")
      cust_b = insert_customer!(tid, now, "Beta Co", "beta@co.com")

      insert_invoice!(tid, now, cust_a.id, "INV-A1", ~D[2026-01-01], ~D[2026-01-20], "100.00")
      insert_invoice!(tid, now, cust_a.id, "INV-A2", ~D[2026-01-01], ~D[2026-01-25], "150.00")
      insert_invoice!(tid, now, cust_b.id, "INV-B1", ~D[2026-01-01], ~D[2026-01-10], "200.00")

      report = ArAging.generate(tid, @as_of)

      assert report.customer_count == 2

      alpha = Enum.find(report.rows, &(&1.customer_name == "Alpha Co"))
      beta = Enum.find(report.rows, &(&1.customer_name == "Beta Co"))

      assert alpha.invoice_count == 2
      assert Decimal.eq?(alpha.total, Decimal.new("250.00"))
      assert beta.invoice_count == 1
      assert Decimal.eq?(beta.total, Decimal.new("200.00"))
    end

    test "summary totals match sum of rows", %{tenant_id: tid, now: now} do
      cust_a = insert_customer!(tid, now, "Sum A", "a@sum.com")
      cust_b = insert_customer!(tid, now, "Sum B", "b@sum.com")

      insert_invoice!(tid, now, cust_a.id, "INV-S1", ~D[2026-01-01], ~D[2026-02-15], "100.00")
      insert_invoice!(tid, now, cust_b.id, "INV-S2", ~D[2025-12-01], ~D[2026-01-10], "200.00")

      report = ArAging.generate(tid, @as_of)

      row_total = Enum.reduce(report.rows, Decimal.new(0), &Decimal.add(&1.total, &2))
      assert Decimal.eq?(report.total_outstanding, row_total)

      row_current = Enum.reduce(report.rows, Decimal.new(0), &Decimal.add(&1.current, &2))
      assert Decimal.eq?(report.total_current, row_current)
    end

    test "groups native totals by currency and does not publish a mixed legacy total", %{
      tenant_id: tid,
      now: now
    } do
      customer = insert_customer!(tid, now, "Multi Currency", "multi@example.com")

      insert_invoice!(
        tid,
        now,
        customer.id,
        "INV-USD",
        ~D[2026-01-01],
        ~D[2026-01-15],
        "100.00"
      )

      insert_invoice!(
        tid,
        now,
        customer.id,
        "INV-EUR",
        ~D[2026-01-01],
        ~D[2026-01-15],
        "200.00",
        currency: "EUR"
      )

      report = ArAging.generate(tid, @as_of)

      assert report.customer_count == 1
      assert Enum.sort(Enum.map(report.rows, & &1.currency)) == ["EUR", "USD"]
      assert Decimal.eq?(report.totals_by_currency["USD"].total_outstanding, "100.00")
      assert Decimal.eq?(report.totals_by_currency["EUR"].total_outstanding, "200.00")
      assert is_nil(report.total_outstanding)
      assert is_nil(report.functional_total_outstanding)
      refute report.functional_totals_complete?
    end

    test "calculates weighted average days outstanding", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Avg Co", "avg@co.com")

      # Invoice 1: $100, 10 days outstanding (due Jan 21)
      insert_invoice!(tid, now, cust.id, "INV-W1", ~D[2026-01-01], ~D[2026-01-21], "100.00")
      # Invoice 2: $300, 30 days outstanding (due Jan 1)
      insert_invoice!(tid, now, cust.id, "INV-W2", ~D[2025-12-01], ~D[2026-01-01], "300.00")

      report = ArAging.generate(tid, @as_of)

      # Weighted avg = (100*10 + 300*30) / (100+300) = (1000+9000)/400 = 25.0
      assert_in_delta report.weighted_avg_days_outstanding, 25.0, 0.01
    end

    test "defaults to sorting by customer_name ascending", %{tenant_id: tid, now: now} do
      insert_customer!(tid, now, "Zulu Corp", "z@corp.com")
      |> then(
        &insert_invoice!(tid, now, &1.id, "INV-Z", ~D[2026-01-01], ~D[2026-01-20], "100.00")
      )

      insert_customer!(tid, now, "Alpha Corp", "a@corp.com")
      |> then(
        &insert_invoice!(tid, now, &1.id, "INV-A", ~D[2026-01-01], ~D[2026-01-20], "100.00")
      )

      report = ArAging.generate(tid, @as_of)

      names = Enum.map(report.rows, & &1.customer_name)
      assert names == ["Alpha Corp", "Zulu Corp"]
      assert report.sort_by == :customer_name
      assert report.sort_dir == :asc
    end

    test "sorts by total descending", %{tenant_id: tid, now: now} do
      insert_customer!(tid, now, "Small Co", "s@co.com")
      |> then(
        &insert_invoice!(tid, now, &1.id, "INV-S", ~D[2026-01-01], ~D[2026-01-20], "100.00")
      )

      insert_customer!(tid, now, "Big Co", "b@co.com")
      |> then(
        &insert_invoice!(tid, now, &1.id, "INV-B", ~D[2026-01-01], ~D[2026-01-20], "500.00")
      )

      report = ArAging.generate(tid, @as_of, sort_by: :total, sort_dir: :desc)

      names = Enum.map(report.rows, & &1.customer_name)
      assert names == ["Big Co", "Small Co"]
    end

    test "handles nil customer_id as Unassigned", %{tenant_id: tid, now: now} do
      # Invoice with no customer
      insert_invoice!(tid, now, nil, "INV-NONE", ~D[2026-01-01], ~D[2026-01-20], "100.00")

      report = ArAging.generate(tid, @as_of)

      assert length(report.rows) == 1
      row = hd(report.rows)
      assert row.customer_name == "Unassigned"
      assert row.customer_id == nil
    end

    test "excludes invoices issued after as_of_date", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Future Inc", "f@inc.com")

      # Document date is after the as_of date
      insert_invoice!(tid, now, cust.id, "INV-FUT", ~D[2026-02-15], ~D[2026-03-15], "100.00")
      # Document date is before, should be included
      insert_invoice!(tid, now, cust.id, "INV-OK", ~D[2026-01-15], ~D[2026-02-15], "200.00")

      report = ArAging.generate(tid, @as_of)

      assert length(report.rows) == 1
      row = hd(report.rows)
      assert Decimal.eq?(row.total, Decimal.new("200.00"))
    end

    test "bucket boundaries: exactly 30 days is 1-30, exactly 31 is 31-60", %{
      tenant_id: tid,
      now: now
    } do
      cust = insert_customer!(tid, now, "Boundary Co", "bound@co.com")

      # Exactly 30 days past due (due Jan 1, as_of Jan 31)
      insert_invoice!(tid, now, cust.id, "INV-30", ~D[2025-12-01], ~D[2026-01-01], "100.00")
      # Exactly 31 days past due (due Dec 31, as_of Jan 31)
      insert_invoice!(tid, now, cust.id, "INV-31", ~D[2025-11-30], ~D[2025-12-31], "200.00")

      report = ArAging.generate(tid, @as_of)
      row = hd(report.rows)

      assert Decimal.eq?(row.days_1_30, Decimal.new("100.00"))
      assert Decimal.eq?(row.days_31_60, Decimal.new("200.00"))
    end

    test "handles nil effective_date as current", %{tenant_id: tid, now: now} do
      cust = insert_customer!(tid, now, "Nil Date Co", "nil@co.com")

      insert_invoice!(tid, now, cust.id, "INV-NIL", ~D[2026-01-15], nil, "100.00")

      report = ArAging.generate(tid, @as_of)
      row = hd(report.rows)

      assert Decimal.eq?(row.current, Decimal.new("100.00"))
    end
  end

  # --- Helpers ---

  defp dump_uuid!(uuid), do: Ecto.UUID.dump!(uuid)

  defp insert_customer!(tenant_id, now, name, email) do
    id = Ecto.UUID.generate()

    Repo.insert_all("finance_customers", [
      %{
        id: dump_uuid!(id),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: "cust-#{System.unique_integer([:positive])}",
        name: name,
        email: email,
        tax_ids: [],
        metadata: %{},
        source_metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])

    %{id: id, name: name, email: email}
  end

  defp insert_invoice!(
         tenant_id,
         now,
         customer_id,
         doc_number,
         document_date,
         effective_date,
         balance_due,
         opts \\ []
       ) do
    id = Ecto.UUID.generate()
    old_status = Keyword.get(opts, :status, "open")
    total_amount = Keyword.get(opts, :total_amount, balance_due)

    {approval_status, payment_status} =
      case old_status do
        "open" -> {"approved", "unpaid"}
        "paid" -> {"approved", "paid"}
        "partially_paid" -> {"approved", "partially_paid"}
        "draft" -> {"draft", nil}
        "void" -> {"void", nil}
        other -> {other, nil}
      end

    Repo.insert_all("finance_invoices", [
      %{
        id: dump_uuid!(id),
        tenant_id: dump_uuid!(tenant_id),
        customer_id: if(customer_id, do: dump_uuid!(customer_id)),
        source_system: "test",
        source_id: "inv-#{System.unique_integer([:positive])}",
        document_type: "finance.invoice",
        document_number: doc_number,
        document_date: document_date,
        effective_date: effective_date,
        approval_status: approval_status,
        payment_status: payment_status,
        currency: Keyword.get(opts, :currency, "USD"),
        total_amount: Decimal.new(total_amount),
        balance_due: Decimal.new(balance_due),
        metadata: %{},
        tax_details: [],
        discount_details: [],
        source_metadata: %{},
        shipping_details: %{},
        inserted_at: now,
        updated_at: now
      }
    ])

    %{id: id}
  end
end
