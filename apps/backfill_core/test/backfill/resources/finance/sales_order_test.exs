# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.SalesOrderTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Procurement
  alias Backfill.TenantsFixtures

  setup do
    %{tenant: TenantsFixtures.tenant_fixture()}
  end

  describe "ingest action" do
    test "defaults approval_status from draft lifecycle status", %{tenant: tenant} do
      {:ok, sales_order} =
        Procurement.create_canonical_sales_order(
          base_attrs(tenant, %{
            source_id: "so-draft",
            status: :draft
          }),
          tenant: tenant.id,
          authorize?: false
        )

      assert sales_order.status == :draft
      assert sales_order.approval_status == :draft
    end

    test "derives approved approval_status for open lifecycle status", %{tenant: tenant} do
      {:ok, sales_order} =
        Procurement.create_canonical_sales_order(
          base_attrs(tenant, %{
            source_id: "so-open",
            status: :open
          }),
          tenant: tenant.id,
          authorize?: false
        )

      assert sales_order.status == :open
      assert sales_order.approval_status == :approved
    end

    test "accepts fulfillment lifecycle statuses", %{tenant: tenant} do
      {:ok, sales_order} =
        Procurement.create_canonical_sales_order(
          base_attrs(tenant, %{
            source_id: "so-partial-fulfillment",
            status: :partially_fulfilled
          }),
          tenant: tenant.id,
          authorize?: false
        )

      assert sales_order.status == :partially_fulfilled
      assert sales_order.approval_status == :approved
    end

    test "derives void approval_status for canceled lifecycle status", %{tenant: tenant} do
      {:ok, sales_order} =
        Procurement.create_canonical_sales_order(
          base_attrs(tenant, %{
            source_id: "so-canceled",
            status: :canceled
          }),
          tenant: tenant.id,
          authorize?: false
        )

      assert sales_order.status == :canceled
      assert sales_order.approval_status == :void
    end

    test "persists explicit approval_status independently from lifecycle status", %{
      tenant: tenant
    } do
      {:ok, sales_order} =
        Procurement.create_canonical_sales_order(
          base_attrs(tenant, %{
            source_id: "so-pending",
            status: :draft,
            approval_status: :pending_approval
          }),
          tenant: tenant.id,
          authorize?: false
        )

      assert sales_order.status == :draft
      assert sales_order.approval_status == :pending_approval
    end
  end

  defp base_attrs(tenant, attrs) do
    Map.merge(
      %{
        tenant_id: tenant.id,
        source_system: "test",
        source_id: "so-#{System.unique_integer([:positive])}",
        currency: "USD",
        total_amount: Decimal.new("100.00"),
        metadata: %{}
      },
      attrs
    )
  end
end
