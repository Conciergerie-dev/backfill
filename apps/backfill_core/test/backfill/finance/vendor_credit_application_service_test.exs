# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.VendorCreditApplicationServiceTest do
  use Backfill.DataCase, async: true

  alias Backfill.Finance.VendorCreditApplicationService
  alias Backfill.Repo

  alias Backfill.Resources.{
    CanonicalMutation,
    CanonicalVersion,
    DocumentEdge,
    LedgerMutationGroup
  }

  alias Backfill.Resources.Finance.{JournalEntry, VendorBill, VendorCredit}
  alias Backfill.TenantsFixtures

  test "legacy apply and unapply fail before canonical, graph, balance, or GL state" do
    tenant = TenantsFixtures.tenant_fixture()
    before_counts = mutation_counts()
    vendor_credit_id = Ash.UUID.generate()
    bill_id = Ash.UUID.generate()

    assert {:error, :legacy_vendor_credit_application_retired} =
             VendorCreditApplicationService.apply_credit(tenant, vendor_credit_id, %{
               bill_id => Decimal.new("10.00")
             })

    assert {:error, :legacy_vendor_credit_application_retired} =
             VendorCreditApplicationService.apply_credit(tenant, vendor_credit_id, %{})

    assert {:error, :legacy_vendor_credit_application_retired} =
             VendorCreditApplicationService.unapply_credit(tenant, vendor_credit_id, bill_id)

    assert mutation_counts() == before_counts
  end

  test "read-only application lookup remains available" do
    tenant = TenantsFixtures.tenant_fixture()

    assert VendorCreditApplicationService.get_applications(tenant.id, Ash.UUID.generate()) == []
  end

  test "production source has no callers of the retired vendor credit mutators" do
    assert production_callers(
             ~r/VendorCreditApplicationService\.(?:apply_credit|unapply_credit)\s*\(/
           ) == []
  end

  defp mutation_counts do
    for resource <- [
          VendorCredit,
          VendorBill,
          CanonicalVersion,
          CanonicalMutation,
          LedgerMutationGroup,
          DocumentEdge,
          JournalEntry
        ],
        into: %{} do
      {resource, Repo.aggregate(resource, :count, :id)}
    end
  end

  defp production_callers(pattern) do
    core_root = Path.expand("../../../lib", __DIR__)
    app_root = Path.expand("../../../../backfill_app/lib", __DIR__)

    [core_root, app_root]
    |> Enum.flat_map(&Path.wildcard(Path.join(&1, "**/*.ex")))
    |> Enum.reject(&String.ends_with?(&1, "/finance/vendor_credit_application_service.ex"))
    |> Enum.filter(&(File.read!(&1) =~ pattern))
  end
end
