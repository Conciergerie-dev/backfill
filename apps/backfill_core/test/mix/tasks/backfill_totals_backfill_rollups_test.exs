# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Totals.BackfillRollupsTest do
  use Backfill.DataCase, async: false

  import Backfill.FinanceFixtures
  import ExUnit.CaptureIO

  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.{Invoice, SalesReceipt}
  alias Backfill.TenantsFixtures

  @task Mix.Tasks.Backfill.Totals.BackfillRollups

  setup do
    tenant = TenantsFixtures.tenant_fixture()

    invoice =
      ingest_canonical_invoice!(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_id" => "inv-task-backfill",
            "source_system" => "manual",
            "document_number" => "INV-TASK-BACKFILL",
            "currency" => "USD",
            "total_amount" => Decimal.new("105.00"),
            "status" => "approved",
            "issued_at" => ~U[2026-04-20 12:00:00.000000Z]
          }
        },
        tenant: tenant.id
      )

    payload_hash =
      :crypto.hash(:sha256, "inv-task-backfill")
      |> Base.encode16(case: :lower)

    CanonicalVersion
    |> Ash.Changeset.for_create(
      :create_from_canonical,
      %{
        tenant_id: tenant.id,
        document_id: invoice.id,
        document_type: "finance.invoice",
        canonical: %{
          total_amount: "105.00",
          currency: "USD",
          status: "approved",
          issued_at: ~U[2026-04-20 12:00:00.000000Z]
        },
        payload_map: %{
          "currency" => "USD",
          "total_amount" => "105.00",
          "status" => "approved",
          "totals" => %{
            "subtotal" => "100.00",
            "tax" => "10.00",
            "discounts" => "5.00",
            "total" => "105.00"
          },
          "metadata" => %{
            "calculation" => %{
              "totals" => %{
                "currency" => "USD",
                "subtotal" => "100.00",
                "discount" => "5.00",
                "shipping" => "0.00",
                "tax" => "10.00",
                "fee" => "0.00",
                "duty" => "0.00",
                "withholding" => "0.00",
                "rounding" => "0.00",
                "total" => "105.00"
              }
            }
          }
        },
        payload_hash: payload_hash
      },
      tenant: tenant.id
    )
    |> Ash.create!(tenant: tenant.id)

    sales_receipt =
      ingest_sales_receipt!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "sr-task-backfill",
          document_number: "SR-TASK-BACKFILL",
          approval_status: :approved,
          currency: "USD",
          total_amount: Decimal.new("105.00"),
          receipt_date: ~D[2026-04-20],
          metadata: %{}
        },
        tenant: tenant.id
      )

    CanonicalVersion
    |> Ash.Changeset.for_create(
      :create_from_canonical,
      %{
        tenant_id: tenant.id,
        document_id: sales_receipt.id,
        document_type: "finance.sales_receipt",
        canonical: %{
          total_amount: "105.00",
          currency: "USD",
          status: "approved",
          issued_at: ~U[2026-04-20 12:00:00.000000Z]
        },
        payload_map: %{
          "currency" => "USD",
          "total_amount" => "105.00",
          "status" => "approved",
          "totals" => %{
            "subtotal" => "100.00",
            "tax" => "10.00",
            "discounts" => "5.00",
            "total" => "105.00"
          },
          "metadata" => %{
            "calculation" => %{
              "totals" => %{
                "currency" => "USD",
                "subtotal" => "100.00",
                "discount" => "5.00",
                "shipping" => "0.00",
                "tax" => "10.00",
                "fee" => "0.00",
                "duty" => "0.00",
                "withholding" => "0.00",
                "rounding" => "0.00",
                "total" => "105.00"
              }
            }
          }
        },
        payload_hash: Base.encode16(:crypto.hash(:sha256, "sr-task-backfill"), case: :lower)
      },
      tenant: tenant.id
    )
    |> Ash.create!(tenant: tenant.id)

    %{tenant: tenant, invoice: invoice, sales_receipt: sales_receipt}
  end

  test "prints dry-run summary", %{tenant: tenant, invoice: invoice, sales_receipt: sales_receipt} do
    Mix.Task.reenable("backfill.totals.backfill_rollups")

    output =
      capture_io(fn ->
        @task.run(["--tenant", tenant.id])
      end)

    assert output =~ "Mode: dry-run"
    assert output =~ "candidates: 2"
    assert output =~ "invoice:#{invoice.id}"
    assert output =~ "sales_receipt:#{sales_receipt.id}"
    assert output =~ "status=candidate"
  end

  test "emits json in apply mode", %{tenant: tenant, invoice: invoice} do
    Mix.Task.reenable("backfill.totals.backfill_rollups")

    output =
      capture_io(fn ->
        @task.run([
          "--tenant",
          tenant.id,
          "--document-type",
          "invoice",
          "--apply",
          "--yes",
          "--json"
        ])
      end)

    decoded = Jason.decode!(output)

    assert decoded["tenant_id"] == tenant.id
    assert decoded["apply"] == true
    assert decoded["counts"]["applied"] == 1
    assert hd(decoded["rows"])["document_id"] == invoice.id
    assert hd(decoded["rows"])["status"] == "applied"
  end

  test "supports applying sales receipt rollup backfill", %{
    tenant: tenant,
    sales_receipt: sales_receipt
  } do
    Mix.Task.reenable("backfill.totals.backfill_rollups")

    output =
      capture_io(fn ->
        @task.run([
          "--tenant",
          tenant.id,
          "--document-type",
          "sales_receipt",
          "--apply",
          "--yes",
          "--json"
        ])
      end)

    decoded = Jason.decode!(output)

    assert decoded["counts"]["applied"] == 1
    assert hd(decoded["rows"])["document_id"] == sales_receipt.id
    assert hd(decoded["rows"])["status"] == "applied"

    updated = Ash.get!(SalesReceipt, sales_receipt.id, tenant: tenant.id, authorize?: false)
    assert updated.subtotal == Decimal.new("100.00")
    assert updated.tax_amount == Decimal.new("10.00")
    assert updated.discount_amount == Decimal.new("5.00")
  end

  test "re-running --apply is idempotent and reports zero applied", %{tenant: tenant} do
    Mix.Task.reenable("backfill.totals.backfill_rollups")

    capture_io(fn ->
      @task.run(["--tenant", tenant.id, "--apply", "--yes", "--json"])
    end)

    Mix.Task.reenable("backfill.totals.backfill_rollups")

    second_run =
      capture_io(fn ->
        @task.run(["--tenant", tenant.id, "--apply", "--yes", "--json"])
      end)

    decoded = Jason.decode!(second_run)

    assert decoded["counts"]["applied"] == 0
    assert decoded["counts"]["candidates"] == 0
    assert decoded["counts"]["noop"] == 2
    assert decoded["counts"]["scanned"] == 2
  end

  test "does not mutate documents in other tenants", %{
    tenant: tenant,
    invoice: invoice,
    sales_receipt: sales_receipt
  } do
    other_tenant = TenantsFixtures.tenant_fixture()

    other_invoice =
      ingest_canonical_invoice!(
        %{
          tenant_id: other_tenant.id,
          canonical: %{
            "source_id" => "inv-other-tenant",
            "source_system" => "manual",
            "document_number" => "INV-OTHER",
            "currency" => "USD",
            "total_amount" => Decimal.new("50.00"),
            "status" => "approved",
            "issued_at" => ~U[2026-04-20 12:00:00.000000Z]
          }
        },
        tenant: other_tenant.id
      )

    CanonicalVersion
    |> Ash.Changeset.for_create(
      :create_from_canonical,
      %{
        tenant_id: other_tenant.id,
        document_id: other_invoice.id,
        document_type: "finance.invoice",
        canonical: %{
          total_amount: "50.00",
          currency: "USD",
          status: "approved",
          issued_at: ~U[2026-04-20 12:00:00.000000Z]
        },
        payload_map: %{
          "currency" => "USD",
          "total_amount" => "50.00",
          "status" => "approved",
          "totals" => %{
            "subtotal" => "50.00",
            "tax" => "0.00",
            "discounts" => "0.00",
            "total" => "50.00"
          }
        },
        payload_hash: Base.encode16(:crypto.hash(:sha256, "inv-other-tenant"), case: :lower)
      },
      tenant: other_tenant.id
    )
    |> Ash.create!(tenant: other_tenant.id)

    Mix.Task.reenable("backfill.totals.backfill_rollups")

    capture_io(fn ->
      @task.run(["--tenant", tenant.id, "--apply", "--yes", "--json"])
    end)

    target_invoice = Ash.get!(Invoice, invoice.id, tenant: tenant.id, authorize?: false)
    assert target_invoice.subtotal == Decimal.new("100.00")

    target_sr = Ash.get!(SalesReceipt, sales_receipt.id, tenant: tenant.id, authorize?: false)
    assert target_sr.subtotal == Decimal.new("100.00")

    untouched =
      Ash.get!(Invoice, other_invoice.id, tenant: other_tenant.id, authorize?: false)

    assert is_nil(untouched.subtotal)
    assert is_nil(untouched.tax_amount)
    assert is_nil(untouched.discount_amount)
  end

  test "--limit defers excess candidates without dropping them", %{tenant: tenant} do
    Mix.Task.reenable("backfill.totals.backfill_rollups")

    output =
      capture_io(fn ->
        @task.run(["--tenant", tenant.id, "--limit", "1", "--json"])
      end)

    decoded = Jason.decode!(output)

    assert decoded["counts"]["scanned"] == 2
    assert decoded["counts"]["candidates"] == 1
    assert decoded["counts"]["deferred"] == 1

    statuses = Enum.map(decoded["rows"], & &1["status"])
    assert "candidate" in statuses
    assert "deferred" in statuses
  end

  test "blocks documents whose classification is unsafe", %{tenant: tenant} do
    mismatched_invoice =
      ingest_canonical_invoice!(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_id" => "inv-mismatch",
            "source_system" => "manual",
            "document_number" => "INV-MISMATCH",
            "currency" => "USD",
            "total_amount" => Decimal.new("200.00"),
            "status" => "approved",
            "issued_at" => ~U[2026-04-20 12:00:00.000000Z]
          }
        },
        tenant: tenant.id
      )

    CanonicalVersion
    |> Ash.Changeset.for_create(
      :create_from_canonical,
      %{
        tenant_id: tenant.id,
        document_id: mismatched_invoice.id,
        document_type: "finance.invoice",
        canonical: %{
          total_amount: "200.00",
          currency: "USD",
          status: "approved",
          issued_at: ~U[2026-04-20 12:00:00.000000Z]
        },
        payload_map: %{
          "currency" => "USD",
          "total_amount" => "200.00",
          "status" => "approved",
          "totals" => %{
            "subtotal" => "200.00",
            "tax" => "0.00",
            "discounts" => "0.00",
            "total" => "200.00"
          },
          "metadata" => %{
            "calculation" => %{
              "totals" => %{
                "currency" => "USD",
                "subtotal" => "150.00",
                "discount" => "0.00",
                "shipping" => "0.00",
                "tax" => "0.00",
                "fee" => "0.00",
                "duty" => "0.00",
                "withholding" => "0.00",
                "rounding" => "0.00",
                "total" => "150.00"
              }
            }
          }
        },
        payload_hash: Base.encode16(:crypto.hash(:sha256, "inv-mismatch"), case: :lower)
      },
      tenant: tenant.id
    )
    |> Ash.create!(tenant: tenant.id)

    Mix.Task.reenable("backfill.totals.backfill_rollups")

    output =
      capture_io(fn ->
        @task.run([
          "--tenant",
          tenant.id,
          "--document-type",
          "invoice",
          "--apply",
          "--yes",
          "--json"
        ])
      end)

    decoded = Jason.decode!(output)

    mismatched_row =
      Enum.find(decoded["rows"], &(&1["document_id"] == mismatched_invoice.id))

    assert mismatched_row["status"] == "blocked"
    assert mismatched_row["classification"] == "mismatch"

    untouched =
      Ash.get!(Invoice, mismatched_invoice.id, tenant: tenant.id, authorize?: false)

    assert is_nil(untouched.subtotal)
    assert is_nil(untouched.tax_amount)
    assert is_nil(untouched.discount_amount)
  end
end
