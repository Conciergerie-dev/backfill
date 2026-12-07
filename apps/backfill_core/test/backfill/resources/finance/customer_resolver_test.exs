# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.CustomerResolverTest do
  use Backfill.DataCase, async: true

  alias Backfill.Resources.Finance.CustomerResolver
  alias Backfill.TenantsFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()
    %{tenant: tenant}
  end

  describe "resolve_customer_id/2" do
    test "returns nil for nil", %{tenant: tenant} do
      assert CustomerResolver.resolve_customer_id(tenant.id, nil) == nil
    end

    test "returns nil for empty string", %{tenant: tenant} do
      assert CustomerResolver.resolve_customer_id(tenant.id, "") == nil
    end

    test "passes through valid UUID", %{tenant: tenant} do
      uuid = Ash.UUID.generate()
      assert CustomerResolver.resolve_customer_id(tenant.id, uuid) == uuid
    end

    test "resolves customer by source_id", %{tenant: tenant} do
      {:ok, customer} =
        Backfill.Domains.Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cust_src_123",
              "name" => "Source ID Customer"
            }
          },
          tenant: tenant.id
        )

      assert CustomerResolver.resolve_customer_id(tenant.id, "cust_src_123") == customer.id
    end

    test "resolves customer by name", %{tenant: tenant} do
      {:ok, customer} =
        Backfill.Domains.Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cust_name_test",
              "name" => "Unique Customer Name"
            }
          },
          tenant: tenant.id
        )

      assert CustomerResolver.resolve_customer_id(tenant.id, "Unique Customer Name") ==
               customer.id
    end

    test "returns nil for unknown string", %{tenant: tenant} do
      assert CustomerResolver.resolve_customer_id(tenant.id, "nonexistent_customer") == nil
    end
  end
end
