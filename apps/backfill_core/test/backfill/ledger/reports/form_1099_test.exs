# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.Form1099Test do
  use Backfill.DataCase, async: false

  alias Backfill.Ledger.Reports.Form1099
  alias Backfill.Ledger.Reports.UnsupportedCurrencyError
  alias Backfill.Test.TenantRecords

  setup do
    tenant_id = Ecto.UUID.generate()
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    TenantRecords.insert_all(tenant_id, "tenants", [
      %{
        id: dump_uuid!(tenant_id),
        name: "Form 1099 Test",
        slug: "form-1099-#{System.unique_integer([:positive])}",
        inserted_at: now,
        updated_at: now
      }
    ])

    {:ok, tenant_id: tenant_id, now: now}
  end

  describe "generate/3" do
    test "uses cash-basis bill payments and approved expenses only", %{tenant_id: tid, now: now} do
      vendor =
        insert_vendor!(tid, now, "Contractor LLC", tax_id_number: "123456789", tax_id_type: "ein")

      insert_address!(tid, now, vendor.id)

      insert_bill_payment!(tid, now, vendor.source_id, ~D[2025-12-31], "400.00",
        form_type: "1099-NEC"
      )

      insert_expense!(tid, now, vendor.source_id, ~D[2025-06-15], "250.00", form_type: nil)
      insert_bill_payment!(tid, now, vendor.source_id, ~D[2026-01-01], "700.00")

      insert_bill_payment!(tid, now, vendor.source_id, ~D[2025-07-01], "999.00",
        status: "pending"
      )

      insert_bill_payment!(tid, now, vendor.source_id, ~D[2025-08-01], "999.00", status: "void")

      insert_expense!(tid, now, vendor.source_id, ~D[2025-09-01], "999.00",
        approval_status: "draft"
      )

      insert_vendor_bill!(tid, now, vendor.source_id, ~D[2025-05-01], "10000.00")

      report = Form1099.generate(tid, 2025)

      assert report.reporting_currency == "USD"
      assert length(report.rows) == 1
      [row] = report.rows
      assert Decimal.eq?(row.nec_total, Decimal.new("650.00"))
      assert Decimal.eq?(row.misc_total, Decimal.new("0"))
      assert Decimal.eq?(row.total, Decimal.new("650.00"))
      assert row.meets_threshold?
      refute :missing_tin in row.exceptions
      assert Enum.map(row.payments, & &1.source) |> Enum.sort() == [:bill_payment, :expense]
    end

    test "groups NEC and MISC totals with threshold flags", %{tenant_id: tid, now: now} do
      below =
        insert_vendor!(tid, now, "Below Threshold",
          tax_id_number: "111223333",
          tax_id_type: "ssn"
        )

      meets =
        insert_vendor!(tid, now, "Meets Threshold",
          tax_id_number: "223334444",
          tax_id_type: "ein"
        )

      insert_address!(tid, now, below.id)
      insert_address!(tid, now, meets.id)

      insert_bill_payment!(tid, now, below.source_id, ~D[2025-04-01], "599.99",
        form_type: "1099-NEC"
      )

      insert_bill_payment!(tid, now, meets.source_id, ~D[2025-04-01], "600.00",
        form_type: "1099-MISC"
      )

      report = Form1099.generate(tid, 2025)
      assert report.totals.filable_vendor_count == 1
      assert report.totals.below_threshold_count == 1

      below_row = Enum.find(report.rows, &(&1.vendor_name == "Below Threshold"))
      meets_row = Enum.find(report.rows, &(&1.vendor_name == "Meets Threshold"))

      refute below_row.meets_threshold?
      assert meets_row.meets_threshold?
      assert Decimal.eq?(meets_row.misc_total, Decimal.new("600.00"))

      filtered = Form1099.generate(tid, 2025, include_below_threshold: false)
      assert Enum.map(filtered.rows, & &1.vendor_name) == ["Meets Threshold"]
    end

    test "builds exceptions for filable vendors with missing recipient data", %{
      tenant_id: tid,
      now: now
    } do
      ambiguous =
        insert_vendor!(tid, now, "Ambiguous TIN", tax_id_number: "987654321", metadata: %{})

      insert_bill_payment!(tid, now, ambiguous.source_id, ~D[2025-03-01], "700.00")
      insert_bill_payment!(tid, now, "missing-vendor", ~D[2025-03-01], "800.00")

      report = Form1099.generate(tid, 2025, sort_by: :total, sort_dir: :asc)

      ambiguous_row = Enum.find(report.rows, &(&1.vendor_name == "Ambiguous TIN"))
      missing_row = Enum.find(report.rows, &(&1.vendor_id == "missing-vendor"))

      assert ambiguous_row.exceptions == [
               :ambiguous_tin_type,
               :missing_address,
               :missing_w9
             ]

      assert missing_row.exceptions == [
               :missing_recipient_name,
               :missing_tin,
               :missing_address,
               :missing_w9
             ]

      assert report.totals.exception_count == 2
    end

    test "isolates tenants", %{tenant_id: tenant_a, now: now} do
      tenant_b = insert_tenant!(now, "form-1099-other")

      vendor_a =
        insert_vendor!(tenant_a, now, "Tenant A Vendor",
          tax_id_number: "123456789",
          tax_id_type: "ein"
        )

      vendor_b =
        insert_vendor!(tenant_b, now, "Tenant B Vendor",
          tax_id_number: "223456789",
          tax_id_type: "ein"
        )

      insert_bill_payment!(tenant_b, now, vendor_b.source_id, ~D[2025-01-15], "900.00")

      insert_bill_payment!(tenant_a, now, vendor_a.source_id, ~D[2025-01-15], "700.00")

      report = Form1099.generate(tenant_a, 2025)

      assert Enum.map(report.rows, & &1.vendor_name) == ["Tenant A Vendor"]
      assert Decimal.eq?(hd(report.rows).total, Decimal.new("700.00"))
    end

    test "fails closed for non-USD payments", %{tenant_id: tid, now: now} do
      vendor = insert_vendor!(tid, now, "Foreign Vendor", [])

      insert_bill_payment!(tid, now, vendor.source_id, ~D[2025-01-15], "700.00", currency: "CAD")

      assert_raise UnsupportedCurrencyError, ~r/CAD/, fn ->
        Form1099.generate(tid, 2025)
      end
    end
  end

  defp dump_uuid!(uuid), do: Ecto.UUID.dump!(uuid)

  defp insert_tenant!(now, slug_prefix) do
    tenant_id = Ecto.UUID.generate()

    TenantRecords.insert_all(tenant_id, "tenants", [
      %{
        id: dump_uuid!(tenant_id),
        name: "Other 1099 Tenant",
        slug: "#{slug_prefix}-#{System.unique_integer([:positive])}",
        inserted_at: now,
        updated_at: now
      }
    ])

    tenant_id
  end

  defp insert_vendor!(tenant_id, now, name, opts) do
    id = Ecto.UUID.generate()
    source_id = "vendor-#{System.unique_integer([:positive])}"

    TenantRecords.insert_all(tenant_id, "finance_vendors", [
      %{
        id: dump_uuid!(id),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: source_id,
        name: name,
        company_name: Keyword.get(opts, :company_name),
        email: "#{source_id}@example.com",
        tax_ids: Keyword.get(opts, :tax_ids, []),
        tax_id_number: Keyword.get(opts, :tax_id_number),
        tax_id_type: Keyword.get(opts, :tax_id_type),
        metadata: Keyword.get(opts, :metadata, %{"w9_on_file" => true}),
        inserted_at: now,
        updated_at: now
      }
    ])

    %{id: id, source_id: source_id}
  end

  defp insert_address!(tenant_id, now, vendor_id) do
    TenantRecords.insert_all(tenant_id, "finance_addresses", [
      %{
        id: dump_uuid!(Ecto.UUID.generate()),
        tenant_id: dump_uuid!(tenant_id),
        addressable_type: "vendor",
        addressable_id: dump_uuid!(vendor_id),
        address_type: "billing",
        is_default_billing: true,
        is_default_shipping: false,
        line1: "123 Main St",
        city: "Boston",
        state: "MA",
        postal_code: "02110",
        country: "US",
        country_code: "US",
        source_system: "test",
        source_id: "addr-#{System.unique_integer([:positive])}",
        metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])
  end

  defp insert_bill_payment!(tenant_id, now, vendor_source_id, payment_date, amount, opts \\ []) do
    TenantRecords.insert_all(tenant_id, "finance_bill_payments", [
      %{
        id: dump_uuid!(Ecto.UUID.generate()),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: "bp-#{System.unique_integer([:positive])}",
        vendor_id: vendor_source_id,
        payment_number: "BP-#{System.unique_integer([:positive])}",
        amount: Decimal.new(amount),
        currency: Keyword.get(opts, :currency, "USD"),
        payment_date: payment_date,
        is_1099_eligible: Keyword.get(opts, :eligible, true),
        form_1099_type: Keyword.get(opts, :form_type, "1099-NEC"),
        approval_status: "approved",
        status: Keyword.get(opts, :status, "completed"),
        metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])
  end

  defp insert_expense!(tenant_id, now, vendor_source_id, expense_date, amount, opts) do
    TenantRecords.insert_all(tenant_id, "finance_expenses", [
      %{
        id: dump_uuid!(Ecto.UUID.generate()),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: "exp-#{System.unique_integer([:positive])}",
        document_type: "finance.expense",
        expense_number: "EXP-#{System.unique_integer([:positive])}",
        amount: Decimal.new(amount),
        total_amount: Keyword.get(opts, :total_amount),
        currency: Keyword.get(opts, :currency, "USD"),
        document_date: expense_date,
        effective_date: expense_date,
        expense_date: expense_date,
        approval_status: Keyword.get(opts, :approval_status, "approved"),
        vendor_id: vendor_source_id,
        vendor_name: Keyword.get(opts, :vendor_name),
        is_1099_eligible: Keyword.get(opts, :eligible, true),
        form_1099_type: Keyword.get(opts, :form_type, "1099-NEC"),
        payment_method_details: %{},
        metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])
  end

  defp insert_vendor_bill!(tenant_id, now, vendor_source_id, bill_date, total_amount) do
    TenantRecords.insert_all(tenant_id, "finance_vendor_bills", [
      %{
        id: dump_uuid!(Ecto.UUID.generate()),
        tenant_id: dump_uuid!(tenant_id),
        source_system: "test",
        source_id: "bill-#{System.unique_integer([:positive])}",
        document_number: "BILL-#{System.unique_integer([:positive])}",
        vendor_id: vendor_source_id,
        approval_status: "approved",
        payment_status: "unpaid",
        currency: "USD",
        total_amount: Decimal.new(total_amount),
        bill_date: bill_date,
        is_1099_eligible: true,
        form_1099_type: "1099-NEC",
        metadata: %{},
        inserted_at: now,
        updated_at: now
      }
    ])
  end
end
