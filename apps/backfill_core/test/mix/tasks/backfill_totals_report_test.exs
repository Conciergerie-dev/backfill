# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Mix.Tasks.Backfill.Totals.ReportTest do
  use Backfill.DataCase, async: false

  import ExUnit.CaptureIO
  import Backfill.FinanceFixtures

  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.TenantsFixtures

  @task Mix.Tasks.Backfill.Totals.Report

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    Backfill.Repo.put_tenant(tenant.id)

    invoice =
      create_canonical_invoice!(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "inv-task-1",
          document_type: "finance.invoice",
          document_number: "INV-TASK-1",
          currency: "USD",
          total_amount: Decimal.new("100.00"),
          approval_status: :approved,
          recorded_at: ~U[2026-04-01 12:00:00.000000Z],
          amount_paid: Decimal.new("0"),
          balance_due: Decimal.new("100.00")
        },
        tenant: tenant.id
      )

    Repo.insert!(%CanonicalVersion{
      id: Ecto.UUID.generate(),
      tenant_id: tenant.id,
      document_id: invoice.id,
      document_type: "finance.invoice",
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: ~D[2026-04-01],
      effective_date: ~D[2026-04-15],
      recorded_at: ~U[2026-04-01 12:00:00.000000Z],
      payload_hash: Base.encode16(:crypto.hash(:sha256, "inv-task-1"), case: :lower),
      payload: %{
        "source_id" => "inv-task-1",
        "totals" => %{
          "subtotal" => "91.75",
          "tax" => "8.25",
          "discounts" => "0.00",
          "total" => "100.00"
        },
        "metadata" => %{
          "calculation" => %{
            "totals" => %{
              "subtotal" => "91.75",
              "tax" => "8.25",
              "discount" => "0.00",
              "total" => "100.00",
              "currency" => "USD"
            }
          }
        }
      },
      latest: true,
      status: :non_posting,
      version_type: :initial,
      document_status: :active,
      inserted_at: ~U[2026-04-01 12:00:00.000000Z],
      updated_at: ~U[2026-04-01 12:00:00.000000Z]
    })

    %{tenant: tenant, invoice: invoice}
  end

  test "prints human-readable summary", %{tenant: tenant} do
    Mix.Task.reenable("backfill.totals.report")

    output =
      capture_io(fn ->
        @task.run(["--tenant", tenant.id, "--document-type", "invoice"])
      end)

    assert output =~ "Tenant: #{tenant.id}"
    assert output =~ "Document Types: invoice"
    assert output =~ "legacy_payload_rows: 1"
    assert output =~ "match: 1"
  end

  test "emits json and supports legacy-only filtering", %{tenant: tenant, invoice: invoice} do
    Mix.Task.reenable("backfill.totals.report")

    output =
      capture_io(fn ->
        @task.run([
          "--tenant",
          tenant.id,
          "--document-type",
          "invoice",
          "--legacy-only",
          "--json"
        ])
      end)

    decoded = Jason.decode!(output)

    assert decoded["tenant_id"] == tenant.id
    assert decoded["requested_document_types"] == ["invoice"]
    assert decoded["filters"]["legacy_only"] == true
    assert decoded["shown_counts"]["legacy_payload_rows"] == 1
    assert length(decoded["rows"]) == 1
    assert hd(decoded["rows"])["document_id"] == invoice.id
  end

  test "rejects unknown document types", %{tenant: tenant} do
    Mix.Task.reenable("backfill.totals.report")

    assert_raise Mix.Error, fn ->
      capture_io(fn ->
        @task.run(["--tenant", tenant.id, "--document-type", "not_a_real_doctype"])
      end)
    end
  end
end
