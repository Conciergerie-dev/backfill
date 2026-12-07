# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.LinesPersistenceErrorTest do
  use Backfill.DataCase, async: true

  alias Backfill.Documents.LinesPersistence
  alias Backfill.Documents.Versioning
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    invoice = create_invoice!(tenant)

    {:ok, tenant: tenant, invoice: invoice}
  end

  describe "copy_lines_to_version/3" do
    test "propagates read errors instead of returning an empty line list", %{
      tenant: tenant,
      invoice: invoice
    } do
      assert {:error, _reason} =
               LinesPersistence.copy_lines_to_version(invoice.id, "not-a-version-id", tenant.id)
    end

    test "returns an empty line list for a parent version with no lines", %{
      tenant: tenant,
      invoice: invoice
    } do
      assert {:ok, parent_version} =
               Versioning.create_version(invoice, "finance.invoice", tenant.id)

      corrected_invoice = %{invoice | total_amount: Decimal.new("125.00")}

      assert {:ok, correction_version} =
               Versioning.create_version(
                 corrected_invoice,
                 "finance.invoice",
                 tenant.id,
                 parent_version_id: parent_version.id,
                 version_type: :correction
               )

      assert {:ok, []} =
               LinesPersistence.copy_lines_to_version(
                 invoice.id,
                 correction_version.id,
                 tenant.id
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
