# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.SalesTaxLiabilityTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Ledger
  alias Backfill.Ledger.Reports.SalesTaxLiability
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords

  setup do
    tenant =
      TenantsFixtures.tenant_fixture(%{
        id: Ecto.UUID.generate(),
        name: "Sales Tax Liability Test",
        slug: "sales-tax-liability-#{System.unique_integer([:positive])}"
      })

    tax_account =
      account!(tenant.id, %{
        source_id: "tax-#{System.unique_integer([:positive])}",
        name: "Sales Tax Payable",
        code: nil,
        type: "liability",
        sub_type: "other_current_liability",
        slot: "tax"
      })

    cash_account =
      account!(tenant.id, %{
        source_id: "cash-#{System.unique_integer([:positive])}",
        name: "Cash",
        code: "1000-#{System.unique_integer([:positive])}",
        type: "asset",
        sub_type: "bank",
        slot: nil
      })

    {:ok, tenant: tenant, tax_account: tax_account, cash_account: cash_account}
  end

  describe "generate/4" do
    test "returns an empty report when no tax slot is assigned" do
      tenant =
        TenantsFixtures.tenant_fixture(%{
          id: Ecto.UUID.generate(),
          name: "No Tax Slot",
          slug: "no-tax-slot-#{System.unique_integer([:positive])}"
        })

      report = SalesTaxLiability.generate(tenant.id, ~D[2026-01-01], ~D[2026-01-31])

      assert report.rows == []
      assert Decimal.eq?(report.total_tax_collected, Decimal.new(0))
      assert Decimal.eq?(report.total_taxable_sales, Decimal.new(0))
      assert report.group_count == 0
    end

    test "groups posted tax-slot lines by jurisdiction and agency", %{
      tenant: tenant,
      tax_account: tax_account,
      cash_account: cash_account
    } do
      create_entry!(tenant.id, ~D[2026-01-10], cash_account.id, [
        tax_line(tenant.id, tax_account.id, "8.25", %{
          "jurisdiction" => "California",
          "agency" => "CDTFA",
          "taxable_amount" => "100.00"
        })
      ])

      create_entry!(tenant.id, ~D[2026-01-15], cash_account.id, [
        tax_line(tenant.id, tax_account.id, "1.75", %{
          "jurisdiction" => "California",
          "agency" => "CDTFA",
          "taxable_amount" => "20.00"
        })
      ])

      create_entry!(tenant.id, ~D[2026-01-20], cash_account.id, [
        tax_line(tenant.id, tax_account.id, "3.00", %{
          "jurisdiction" => "Washington",
          "agency" => "Washington DOR",
          "taxable_amount" => "40.00"
        })
      ])

      report = SalesTaxLiability.generate(tenant.id, ~D[2026-01-01], ~D[2026-01-31])

      assert report.group_count == 2

      california = Enum.find(report.rows, &(&1.jurisdiction == "California"))
      washington = Enum.find(report.rows, &(&1.jurisdiction == "Washington"))

      assert california.agency == "CDTFA"
      assert Decimal.eq?(california.tax_collected, Decimal.new("10.00"))
      assert Decimal.eq?(california.taxable_sales, Decimal.new("120.00"))
      assert california.document_count == 2

      assert washington.agency == "Washington DOR"
      assert Decimal.eq?(washington.tax_collected, Decimal.new("3.00"))
      assert Decimal.eq?(washington.taxable_sales, Decimal.new("40.00"))

      assert Decimal.eq?(report.total_tax_collected, Decimal.new("13.00"))
      assert Decimal.eq?(report.total_taxable_sales, Decimal.new("160.00"))
    end

    test "nets debit adjustments against tax collected", %{
      tenant: tenant,
      tax_account: tax_account,
      cash_account: cash_account
    } do
      create_entry!(tenant.id, ~D[2026-01-10], cash_account.id, [
        tax_line(tenant.id, tax_account.id, "10.00", %{
          "jurisdiction" => "California",
          "agency" => "CDTFA",
          "taxable_amount" => "100.00"
        })
      ])

      create_entry!(tenant.id, ~D[2026-01-12], cash_account.id, [
        tax_line(tenant.id, tax_account.id, "-2.00", %{
          "jurisdiction" => "California",
          "agency" => "CDTFA",
          "taxable_amount" => "-20.00"
        })
      ])

      report = SalesTaxLiability.generate(tenant.id, ~D[2026-01-01], ~D[2026-01-31])
      row = hd(report.rows)

      assert Decimal.eq?(row.tax_collected, Decimal.new("8.00"))
      assert Decimal.eq?(row.taxable_sales, Decimal.new("80.00"))
    end

    test "uses account_id slot resolution instead of account_code", %{
      tenant: tenant,
      tax_account: tax_account,
      cash_account: cash_account
    } do
      non_slot_tax_code_account =
        account!(tenant.id, %{
          source_id: "other-liability-#{System.unique_integer([:positive])}",
          name: "Other Liability",
          code: "2200",
          type: "liability",
          sub_type: "other_current_liability",
          slot: nil
        })

      create_entry!(tenant.id, ~D[2026-01-10], cash_account.id, [
        tax_line(tenant.id, tax_account.id, "5.00", %{
          "jurisdiction" => "Assigned",
          "agency" => "Assigned Agency",
          "taxable_amount" => "50.00"
        })
      ])

      create_entry!(tenant.id, ~D[2026-01-10], cash_account.id, [
        tax_line(tenant.id, non_slot_tax_code_account.id, "99.00", %{
          "jurisdiction" => "Wrong",
          "agency" => "Wrong Agency",
          "taxable_amount" => "990.00"
        })
      ])

      report = SalesTaxLiability.generate(tenant.id, ~D[2026-01-01], ~D[2026-01-31])

      assert [%{jurisdiction: "Assigned"} = row] = report.rows
      assert Decimal.eq?(row.tax_collected, Decimal.new("5.00"))
      assert Decimal.eq?(row.taxable_sales, Decimal.new("50.00"))
    end

    test "reports nil taxable sales when metadata is missing", %{
      tenant: tenant,
      tax_account: tax_account,
      cash_account: cash_account
    } do
      create_entry!(tenant.id, ~D[2026-01-10], cash_account.id, [
        tax_line(tenant.id, tax_account.id, "5.00", %{
          "jurisdiction" => "Unspecified County",
          "agency" => "Unspecified Agency"
        })
      ])

      report = SalesTaxLiability.generate(tenant.id, ~D[2026-01-01], ~D[2026-01-31])
      row = hd(report.rows)

      assert is_nil(row.taxable_sales)
      assert is_nil(report.total_taxable_sales)
      assert Decimal.eq?(row.tax_collected, Decimal.new("5.00"))
    end
  end

  defp account!(tenant_id, attrs) do
    Ledger.create_canonical_account!(
      Map.merge(
        %{
          tenant_id: tenant_id,
          source_system: "manual",
          active: true,
          metadata: %{}
        },
        attrs
      ),
      tenant: tenant_id
    )
  end

  defp create_entry!(tenant_id, entry_date, balancing_account_id, tax_lines) do
    tax_total =
      Enum.reduce(tax_lines, Decimal.new(0), fn line, acc ->
        credit_amount = Map.get(line, :credit_amount, Decimal.new(0))
        debit_amount = Map.get(line, :debit_amount, Decimal.new(0))

        Decimal.add(acc, Decimal.sub(credit_amount, debit_amount))
      end)

    balancing_line =
      if Decimal.negative?(tax_total) do
        %{
          tenant_id: tenant_id,
          account_id: balancing_account_id,
          credit_amount: Decimal.abs(tax_total)
        }
      else
        %{
          tenant_id: tenant_id,
          account_id: balancing_account_id,
          debit_amount: tax_total
        }
      end

    lines =
      [balancing_line | tax_lines]
      |> Enum.with_index(1)
      |> Enum.map(fn {line, index} ->
        line
        |> Map.put(:tenant_id, tenant_id)
        |> Map.put(:line_number, index)
      end)

    Ledger.create_journal_entry!(
      %{
        tenant_id: tenant_id,
        entry_date: entry_date,
        status: :posted,
        lines: lines
      },
      tenant: tenant_id
    )
  end

  defp tax_line(tenant_id, account_id, amount, metadata) do
    amount = Decimal.new(amount)

    base = %{
      account_id: account_id,
      source_version_id: create_version!(tenant_id).id,
      metadata: metadata
    }

    if Decimal.negative?(amount) do
      Map.put(base, :debit_amount, Decimal.abs(amount))
    else
      Map.put(base, :credit_amount, amount)
    end
  end

  defp create_version!(tenant_id) do
    now = DateTime.utc_now()
    document_id = Ecto.UUID.generate()

    TenantRecords.insert!(tenant_id, %CanonicalVersion{
      id: Ecto.UUID.generate(),
      tenant_id: tenant_id,
      document_id: document_id,
      document_type: "sales_receipt",
      currency: "USD",
      total_amount: Decimal.new("0.00"),
      document_date: ~D[2026-01-01],
      recorded_at: now,
      payload_hash: Base.encode16(:crypto.hash(:sha256, document_id), case: :lower),
      payload: %{"source_id" => document_id},
      latest: true,
      status: :non_posting,
      version_type: :initial,
      document_status: :active,
      inserted_at: now,
      updated_at: now
    })
  end
end
