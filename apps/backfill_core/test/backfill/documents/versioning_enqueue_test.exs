# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.VersioningEnqueueTest do
  use Backfill.DataCase, async: true

  alias Backfill.Documents.Versioning
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  @moduletag capture_log: true

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    invoice = create_invoice!(tenant)

    {:ok, tenant: tenant, invoice: invoice}
  end

  describe "create_version_and_enqueue/4" do
    test "returns an error when policy enqueue fails", %{tenant: tenant, invoice: invoice} do
      assert {:error, :forced_enqueue_failure} =
               Versioning.create_version_and_enqueue(
                 invoice,
                 "finance.invoice",
                 tenant.id,
                 policy_enqueue_fun: fn version, tenant_id ->
                   assert version.id
                   assert tenant_id == tenant.id

                   {:error, :forced_enqueue_failure}
                 end
               )
    end

    test "preserves accounting dates instead of using the ingestion timestamp", %{
      tenant: tenant,
      invoice: invoice
    } do
      invoice = %{
        invoice
        | document_date: ~D[2026-01-15],
          effective_date: ~D[2026-02-01],
          recorded_at: ~U[2026-07-17 18:30:00Z]
      }

      assert {:ok, version} =
               Versioning.create_version(invoice, "finance.invoice", tenant.id)

      assert version.document_date == ~D[2026-01-15]
      assert version.effective_date == ~D[2026-02-01]
      assert DateTime.compare(version.recorded_at, ~U[2026-01-15 00:00:00Z]) == :eq
    end

    test "does not accept recorded_at as a source accounting date", %{
      tenant: tenant,
      invoice: invoice
    } do
      invoice = %{
        invoice
        | document_date: nil,
          effective_date: nil,
          recorded_at: ~U[2026-07-17 18:30:00Z]
      }

      assert {:error, reason} =
               Versioning.create_version(
                 invoice,
                 "finance.invoice",
                 tenant.id,
                 payload_map: %{
                   "currency" => "USD",
                   "document_type" => "finance.invoice",
                   "total_amount" => "100.00"
                 }
               )

      assert Exception.message(reason) =~ "must include a source accounting date"
    end
  end

  describe "create_correction_version_and_enqueue/4" do
    test "returns an error when policy enqueue fails after correction version creation", %{
      tenant: tenant,
      invoice: invoice
    } do
      assert {:ok, _initial_version} =
               Versioning.create_version(invoice, "finance.invoice", tenant.id)

      corrected_invoice = %{invoice | total_amount: Decimal.new("125.00")}

      assert {:error, :forced_enqueue_failure} =
               Versioning.create_correction_version_and_enqueue(
                 corrected_invoice,
                 "finance.invoice",
                 tenant.id,
                 policy_enqueue_fun: fn version, tenant_id ->
                   assert version.id
                   assert tenant_id == tenant.id

                   {:error, :forced_enqueue_failure}
                 end
               )
    end
  end

  defp create_invoice!(tenant) do
    attrs = %{
      tenant_id: tenant.id,
      source_system: "test",
      source_id: "inv-#{System.unique_integer([:positive])}",
      document_type: "finance.invoice",
      currency: "USD",
      total_amount: Decimal.new("100.00"),
      document_date: ~D[2026-01-15],
      effective_date: ~D[2026-01-15]
    }

    {:ok, invoice} = create_canonical_invoice(attrs, tenant: tenant.id)
    invoice
  end
end
