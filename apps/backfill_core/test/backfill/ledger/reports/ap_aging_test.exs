# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.ApAgingTest do
  use Backfill.DataCase, async: false

  alias Backfill.Ledger.Reports.ApAging
  alias Backfill.Repo

  @as_of ~D[2026-01-31]

  setup do
    tenant_id = Backfill.TenantsFixtures.tenant_fixture().id
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    Repo.put_tenant(tenant_id)

    {:ok, tenant_id: tenant_id, now: now}
  end

  describe "generate/3" do
    test "returns empty report when no open bills", %{tenant_id: tid} do
      report = ApAging.generate(tid, @as_of)

      assert report.tenant_id == tid
      assert report.as_of_date == @as_of
      assert report.rows == []
      assert Decimal.eq?(report.total_outstanding, Decimal.new(0))
      assert Decimal.eq?(report.total_overdue, Decimal.new(0))
      assert report.vendor_count == 0
      assert report.weighted_avg_days_outstanding == 0.0
    end

    test "assigns bills to correct aging buckets based on due_date", %{
      tenant_id: tid,
      now: now
    } do
      vendor_sid = insert_vendor!(tid, now, "Acme Supplies", "acme@supplies.com")

      # Current: due Feb 15 (after as_of Jan 31)
      insert_bill!(tid, now, vendor_sid, "BILL-001", ~D[2026-01-15], ~D[2026-02-15], "100.00")
      # 1-30 days: due Jan 10 (21 days past due)
      insert_bill!(tid, now, vendor_sid, "BILL-002", ~D[2025-12-10], ~D[2026-01-10], "200.00")
      # 31-60 days: due Dec 15 (47 days past due)
      insert_bill!(tid, now, vendor_sid, "BILL-003", ~D[2025-12-01], ~D[2025-12-15], "300.00")
      # 61-90 days: due Nov 10 (82 days past due)
      insert_bill!(tid, now, vendor_sid, "BILL-004", ~D[2025-11-01], ~D[2025-11-10], "400.00")
      # 90+ days: due Oct 1 (122 days past due)
      insert_bill!(tid, now, vendor_sid, "BILL-005", ~D[2025-09-15], ~D[2025-10-01], "500.00")

      report = ApAging.generate(tid, @as_of)

      assert length(report.rows) == 1
      row = hd(report.rows)

      assert Decimal.eq?(row.current, Decimal.new("100.00"))
      assert Decimal.eq?(row.days_1_30, Decimal.new("200.00"))
      assert Decimal.eq?(row.days_31_60, Decimal.new("300.00"))
      assert Decimal.eq?(row.days_61_90, Decimal.new("400.00"))
      assert Decimal.eq?(row.days_90_plus, Decimal.new("500.00"))
      assert Decimal.eq?(row.total, Decimal.new("1500.00"))
    end

    test "uses due_date (not bill_date) for aging", %{tenant_id: tid, now: now} do
      vendor_sid = insert_vendor!(tid, now, "Test Co", "test@co.com")

      # bill_date is old, but due_date is in the future => current
      insert_bill!(tid, now, vendor_sid, "BILL-A", ~D[2025-10-01], ~D[2026-02-28], "100.00")

      report = ApAging.generate(tid, @as_of)
      row = hd(report.rows)

      assert Decimal.eq?(row.current, Decimal.new("100.00"))
      assert Decimal.eq?(row.days_1_30, Decimal.new(0))
    end

    test "uses total_amount for bill amounts", %{tenant_id: tid, now: now} do
      vendor_sid = insert_vendor!(tid, now, "Amount Co", "amount@co.com")

      insert_bill!(tid, now, vendor_sid, "BILL-T", ~D[2026-01-01], ~D[2026-01-15], "750.00")

      report = ApAging.generate(tid, @as_of)
      row = hd(report.rows)

      assert Decimal.eq?(row.days_1_30, Decimal.new("750.00"))
      assert Decimal.eq?(row.total, Decimal.new("750.00"))
    end

    test "ages only the remaining partial balance and marks legacy history", %{
      tenant_id: tid,
      now: now
    } do
      vendor = insert_vendor!(tid, now, "Partial Vendor", "partial@example.com")

      insert_bill!(tid, now, vendor, "PARTIAL", ~D[2026-01-01], ~D[2026-01-15], "1000",
        status: "partially_paid",
        amount_paid: "400",
        amount_remaining: "600"
      )

      insert_bill!(tid, now, vendor, "LEGACY-PARTIAL", ~D[2026-01-01], ~D[2026-01-15], "500",
        status: "partially_paid",
        amount_paid: "200"
      )

      report = ApAging.generate(tid, @as_of)
      assert Decimal.eq?(report.total_outstanding, "900")
      assert Decimal.eq?(report.total_1_30, "900")
      refute report.historical_complete?
      assert report.legacy_document_count == 2
      assert Enum.all?(hd(report.rows).bills, &(not &1.historical_complete?))
    end

    test "excludes paid and draft bills", %{tenant_id: tid, now: now} do
      vendor_sid = insert_vendor!(tid, now, "Filter Co", "filter@co.com")

      # Only open bills should appear
      insert_bill!(tid, now, vendor_sid, "BILL-OPEN", ~D[2026-01-01], ~D[2026-01-15], "100.00",
        status: "open"
      )

      insert_bill!(tid, now, vendor_sid, "BILL-PAID", ~D[2026-01-01], ~D[2026-01-15], "200.00",
        status: "paid"
      )

      insert_bill!(tid, now, vendor_sid, "BILL-DRAFT", ~D[2026-01-01], ~D[2026-01-15], "300.00",
        status: "draft"
      )

      report = ApAging.generate(tid, @as_of)

      assert length(report.rows) == 1
      row = hd(report.rows)
      assert Decimal.eq?(row.total, Decimal.new("100.00"))
    end

    test "includes approved legacy bills without a payment status", %{tenant_id: tid, now: now} do
      vendor_sid = insert_vendor!(tid, now, "Legacy Co", "legacy@example.com")

      insert_bill!(
        tid,
        now,
        vendor_sid,
        "BILL-LEGACY",
        ~D[2026-01-01],
        ~D[2026-01-15],
        "100.00",
        payment_status: nil
      )

      report = ApAging.generate(tid, @as_of)

      assert [%{document_number: "BILL-LEGACY"}] = hd(report.rows).bills
      assert Decimal.eq?(report.total_outstanding, Decimal.new("100.00"))
    end

    test "groups bills by vendor correctly", %{tenant_id: tid, now: now} do
      vendor_a = insert_vendor!(tid, now, "Alpha Vendor", "alpha@vendor.com")
      vendor_b = insert_vendor!(tid, now, "Beta Vendor", "beta@vendor.com")

      insert_bill!(tid, now, vendor_a, "BILL-A1", ~D[2026-01-01], ~D[2026-01-20], "100.00")
      insert_bill!(tid, now, vendor_a, "BILL-A2", ~D[2026-01-01], ~D[2026-01-25], "150.00")
      insert_bill!(tid, now, vendor_b, "BILL-B1", ~D[2026-01-01], ~D[2026-01-10], "200.00")

      report = ApAging.generate(tid, @as_of)

      assert report.vendor_count == 2

      alpha = Enum.find(report.rows, &(&1.vendor_name == "Alpha Vendor"))
      beta = Enum.find(report.rows, &(&1.vendor_name == "Beta Vendor"))

      assert alpha.bill_count == 2
      assert Decimal.eq?(alpha.total, Decimal.new("250.00"))
      assert beta.bill_count == 1
      assert Decimal.eq?(beta.total, Decimal.new("200.00"))
    end

    test "summary totals match sum of rows", %{tenant_id: tid, now: now} do
      vendor_a = insert_vendor!(tid, now, "Sum A", "a@sum.com")
      vendor_b = insert_vendor!(tid, now, "Sum B", "b@sum.com")

      insert_bill!(tid, now, vendor_a, "BILL-S1", ~D[2026-01-01], ~D[2026-02-15], "100.00")
      insert_bill!(tid, now, vendor_b, "BILL-S2", ~D[2025-12-01], ~D[2026-01-10], "200.00")

      report = ApAging.generate(tid, @as_of)

      row_total = Enum.reduce(report.rows, Decimal.new(0), &Decimal.add(&1.total, &2))
      assert Decimal.eq?(report.total_outstanding, row_total)

      row_current = Enum.reduce(report.rows, Decimal.new(0), &Decimal.add(&1.current, &2))
      assert Decimal.eq?(report.total_current, row_current)
    end

    test "groups native totals by currency and does not publish a mixed legacy total", %{
      tenant_id: tid,
      now: now
    } do
      vendor = insert_vendor!(tid, now, "Multi Currency", "multi@example.com")

      insert_bill!(tid, now, vendor, "BILL-USD", ~D[2026-01-01], ~D[2026-01-15], "100.00")

      insert_bill!(
        tid,
        now,
        vendor,
        "BILL-EUR",
        ~D[2026-01-01],
        ~D[2026-01-15],
        "200.00",
        currency: "EUR"
      )

      report = ApAging.generate(tid, @as_of)

      assert report.vendor_count == 1
      assert Enum.sort(Enum.map(report.rows, & &1.currency)) == ["EUR", "USD"]
      assert Decimal.eq?(report.totals_by_currency["USD"].total_outstanding, "100.00")
      assert Decimal.eq?(report.totals_by_currency["EUR"].total_outstanding, "200.00")
      assert is_nil(report.total_outstanding)
      assert is_nil(report.functional_total_outstanding)
      refute report.functional_totals_complete?
    end

    test "calculates weighted average days outstanding", %{tenant_id: tid, now: now} do
      vendor_sid = insert_vendor!(tid, now, "Avg Co", "avg@co.com")

      # Bill 1: $100, 10 days outstanding (due Jan 21)
      insert_bill!(tid, now, vendor_sid, "BILL-W1", ~D[2026-01-01], ~D[2026-01-21], "100.00")
      # Bill 2: $300, 30 days outstanding (due Jan 1)
      insert_bill!(tid, now, vendor_sid, "BILL-W2", ~D[2025-12-01], ~D[2026-01-01], "300.00")

      report = ApAging.generate(tid, @as_of)

      # Weighted avg = (100*10 + 300*30) / (100+300) = (1000+9000)/400 = 25.0
      assert_in_delta report.weighted_avg_days_outstanding, 25.0, 0.01
    end

    test "defaults to sorting by vendor_name ascending", %{tenant_id: tid, now: now} do
      vendor_z = insert_vendor!(tid, now, "Zulu Corp", "z@corp.com")
      insert_bill!(tid, now, vendor_z, "BILL-Z", ~D[2026-01-01], ~D[2026-01-20], "100.00")

      vendor_a = insert_vendor!(tid, now, "Alpha Corp", "a@corp.com")
      insert_bill!(tid, now, vendor_a, "BILL-A", ~D[2026-01-01], ~D[2026-01-20], "100.00")

      report = ApAging.generate(tid, @as_of)

      names = Enum.map(report.rows, & &1.vendor_name)
      assert names == ["Alpha Corp", "Zulu Corp"]
      assert report.sort_by == :vendor_name
      assert report.sort_dir == :asc
    end

    test "sorts by total descending", %{tenant_id: tid, now: now} do
      vendor_s = insert_vendor!(tid, now, "Small Co", "s@co.com")
      insert_bill!(tid, now, vendor_s, "BILL-S", ~D[2026-01-01], ~D[2026-01-20], "100.00")

      vendor_b = insert_vendor!(tid, now, "Big Co", "b@co.com")
      insert_bill!(tid, now, vendor_b, "BILL-B", ~D[2026-01-01], ~D[2026-01-20], "500.00")

      report = ApAging.generate(tid, @as_of, sort_by: :total, sort_dir: :desc)

      names = Enum.map(report.rows, & &1.vendor_name)
      assert names == ["Big Co", "Small Co"]
    end

    test "handles unmatched vendor_id as Unassigned", %{tenant_id: tid, now: now} do
      # Bill with a vendor_id that has no matching vendor record
      insert_bill!(
        tid,
        now,
        "nonexistent-vendor",
        "BILL-NONE",
        ~D[2026-01-01],
        ~D[2026-01-20],
        "100.00"
      )

      report = ApAging.generate(tid, @as_of)

      assert length(report.rows) == 1
      row = hd(report.rows)
      assert row.vendor_name == "Unassigned"
      assert row.vendor_id == nil
      assert String.starts_with?(row.vendor_identity, "unassigned:")
      assert {:ok, _} = Jason.encode(report)
    end

    test "excludes bills issued after as_of_date", %{tenant_id: tid, now: now} do
      vendor_sid = insert_vendor!(tid, now, "Future Inc", "f@inc.com")

      # bill_date is after the as_of date
      insert_bill!(tid, now, vendor_sid, "BILL-FUT", ~D[2026-02-15], ~D[2026-03-15], "100.00")
      # bill_date is before, should be included
      insert_bill!(tid, now, vendor_sid, "BILL-OK", ~D[2026-01-15], ~D[2026-02-15], "200.00")

      report = ApAging.generate(tid, @as_of)

      assert length(report.rows) == 1
      row = hd(report.rows)
      assert Decimal.eq?(row.total, Decimal.new("200.00"))
    end

    test "bucket boundaries: exactly 30 days is 1-30, exactly 31 is 31-60", %{
      tenant_id: tid,
      now: now
    } do
      vendor_sid = insert_vendor!(tid, now, "Boundary Co", "bound@co.com")

      # Exactly 30 days past due (due Jan 1, as_of Jan 31)
      insert_bill!(tid, now, vendor_sid, "BILL-30", ~D[2025-12-01], ~D[2026-01-01], "100.00")
      # Exactly 31 days past due (due Dec 31, as_of Jan 31)
      insert_bill!(tid, now, vendor_sid, "BILL-31", ~D[2025-11-30], ~D[2025-12-31], "200.00")

      report = ApAging.generate(tid, @as_of)
      row = hd(report.rows)

      assert Decimal.eq?(row.days_1_30, Decimal.new("100.00"))
      assert Decimal.eq?(row.days_31_60, Decimal.new("200.00"))
    end

    test "handles nil due_date as current", %{tenant_id: tid, now: now} do
      vendor_sid = insert_vendor!(tid, now, "Nil Date Co", "nil@co.com")

      insert_bill!(tid, now, vendor_sid, "BILL-NIL", ~D[2026-01-15], nil, "100.00")

      report = ApAging.generate(tid, @as_of)
      row = hd(report.rows)

      assert Decimal.eq?(row.current, Decimal.new("100.00"))
    end
  end

  # --- Helpers ---

  defp dump_uuid!(uuid), do: Ecto.UUID.dump!(uuid)

  defp insert_vendor!(tenant_id, now, name, email) do
    id = Ecto.UUID.generate()
    source_id = "vendor-#{System.unique_integer([:positive])}"

    Repo.insert_all("finance_vendors", [
      %{
        id: dump_uuid!(id),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: source_id,
        name: name,
        email: email,
        tax_ids: [],
        metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])

    # Return the source_id since VendorBill.vendor_id references source_id, not UUID
    source_id
  end

  defp insert_bill!(
         tenant_id,
         now,
         vendor_source_id,
         doc_number,
         bill_date,
         due_date,
         total_amount,
         opts \\ []
       ) do
    id = Ecto.UUID.generate()
    old_status = Keyword.get(opts, :status, "open")

    {approval_status, payment_status} =
      case old_status do
        "open" -> {"approved", "unpaid"}
        "paid" -> {"approved", "paid"}
        "partially_paid" -> {"approved", "partially_paid"}
        "draft" -> {"draft", nil}
        "void" -> {"void", nil}
        other -> {other, nil}
      end

    Repo.insert_all("finance_vendor_bills", [
      %{
        id: dump_uuid!(id),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: "bill-#{System.unique_integer([:positive])}",
        document_number: doc_number,
        vendor_id: vendor_source_id,
        approval_status: approval_status,
        payment_status: Keyword.get(opts, :payment_status, payment_status),
        currency: Keyword.get(opts, :currency, "USD"),
        total_amount: Decimal.new(total_amount),
        amount_paid: Decimal.new(Keyword.get(opts, :amount_paid, "0")),
        amount_remaining:
          if(Keyword.has_key?(opts, :amount_remaining),
            do: Decimal.new(Keyword.fetch!(opts, :amount_remaining))
          ),
        bill_date: bill_date,
        due_date: due_date,
        metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])

    %{id: id}
  end
end
