# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.InvoicePolicyTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.AccountsFixtures

  describe "Invoice policies" do
    setup do
      # Create admin and member fixtures
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(tenant, role: :member, email: "member@test.com")

      member_actor = Actor.new(member_user, tenant, member_tenant_user)

      # Create a test invoice
      {:ok, invoice} =
        Invoice
        |> Ash.Changeset.for_create(:create, %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: "inv-#{System.unique_integer()}",
          document_type: "finance.invoice",
          currency: "USD",
          total_amount: Decimal.new("100.00")
        })
        |> Ash.create(authorize?: false, tenant: tenant.id)

      %{
        tenant: tenant,
        admin_actor: admin_actor,
        member_actor: member_actor,
        invoice: invoice
      }
    end

    test "admin can read invoices", %{tenant: tenant, admin_actor: actor, invoice: invoice} do
      assert {:ok, result} =
               Invoice
               |> Ash.Query.filter(id == ^invoice.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == invoice.id
    end

    test "member can read invoices", %{tenant: tenant, member_actor: actor, invoice: invoice} do
      assert {:ok, result} =
               Invoice
               |> Ash.Query.filter(id == ^invoice.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == invoice.id
    end

    test "admin can update invoices", %{tenant: tenant, admin_actor: actor, invoice: invoice} do
      assert {:ok, updated} =
               invoice
               |> Ash.Changeset.for_update(:update, %{payment_status: :paid})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.payment_status == :paid
    end

    test "member can update invoices (has finance:write)", %{
      tenant: tenant,
      member_actor: actor,
      invoice: invoice
    } do
      assert {:ok, updated} =
               invoice
               |> Ash.Changeset.for_update(:update, %{payment_status: :paid})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert updated.payment_status == :paid
    end

    test "admin can create invoices", %{tenant: tenant, admin_actor: actor} do
      assert {:ok, invoice} =
               Invoice
               |> Ash.Changeset.for_create(:create, %{
                 tenant_id: tenant.id,
                 source_system: "test",
                 source_id: "inv-admin-#{System.unique_integer()}",
                 document_type: "finance.invoice",
                 currency: "USD",
                 total_amount: Decimal.new("200.00")
               })
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert invoice.total_amount == Decimal.new("200.00")
    end

    test "system admin bypasses all policies", %{tenant: tenant, invoice: invoice} do
      system_actor = Actor.system()

      assert {:ok, _result} =
               Invoice
               |> Ash.Query.filter(id == ^invoice.id)
               |> Ash.read_one(actor: system_actor, authorize?: true, tenant: tenant.id)
    end

    test "nil actor cannot read invoices", %{tenant: tenant, invoice: invoice} do
      assert {:error, %Ash.Error.Forbidden{}} =
               Invoice
               |> Ash.Query.filter(id == ^invoice.id)
               |> Ash.read_one(actor: nil, authorize?: true, tenant: tenant.id)
    end

    test "actor without role cannot read invoices", %{tenant: tenant, invoice: invoice} do
      bad_actor = %{name: "no role"}

      assert {:error, %Ash.Error.Forbidden{}} =
               Invoice
               |> Ash.Query.filter(id == ^invoice.id)
               |> Ash.read_one(actor: bad_actor, authorize?: true, tenant: tenant.id)
    end
  end
end
