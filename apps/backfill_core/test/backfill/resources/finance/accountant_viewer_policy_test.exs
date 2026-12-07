# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.AccountantViewerPolicyTest do
  use Backfill.DataCase, async: false

  require Ash.Query

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Domains.Ledger
  alias Backfill.Resources.Finance.Invoice

  describe "granular role policies" do
    setup do
      {admin_user, tenant, admin_tenant_user, _} = AccountsFixtures.admin_fixture()
      admin_actor = Actor.new(admin_user, tenant, admin_tenant_user)

      {member_user, member_tenant_user} =
        AccountsFixtures.add_user_to_tenant(
          tenant,
          role: :member,
          email: "member-#{System.unique_integer()}@test.com"
        )

      {accountant_user, accountant_tenant_user} =
        AccountsFixtures.add_user_to_tenant(
          tenant,
          role: :accountant,
          email: "accountant-#{System.unique_integer()}@test.com"
        )

      {viewer_user, viewer_tenant_user} =
        AccountsFixtures.add_user_to_tenant(
          tenant,
          role: :viewer,
          email: "viewer-#{System.unique_integer()}@test.com"
        )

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
        member_actor: Actor.new(member_user, tenant, member_tenant_user),
        accountant_actor: Actor.new(accountant_user, tenant, accountant_tenant_user),
        viewer_actor: Actor.new(viewer_user, tenant, viewer_tenant_user),
        invoice: invoice
      }
    end

    test "accountant can read invoices but cannot create or update them", %{
      tenant: tenant,
      accountant_actor: actor,
      invoice: invoice
    } do
      assert {:ok, result} =
               Invoice
               |> Ash.Query.filter(id == ^invoice.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == invoice.id

      assert {:error, %Ash.Error.Forbidden{}} =
               Invoice
               |> Ash.Changeset.for_create(:create, %{
                 tenant_id: tenant.id,
                 source_system: "test",
                 source_id: "inv-accountant-#{System.unique_integer()}",
                 document_type: "finance.invoice",
                 currency: "USD",
                 total_amount: Decimal.new("200.00")
               })
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert {:error, %Ash.Error.Forbidden{}} =
               invoice
               |> Ash.Changeset.for_update(:update, %{payment_status: :paid})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)
    end

    test "accountant can create and post journal entries", %{
      tenant: tenant,
      accountant_actor: actor
    } do
      assert {:ok, entry} =
               Ledger.create_journal_entry(
                 %{
                   tenant_id: tenant.id,
                   entry_date: Date.utc_today(),
                   entry_number: "ACCT-JE-#{System.unique_integer()}"
                 },
                 tenant: tenant.id,
                 actor: actor
               )

      assert {:ok, posted} = Ledger.post_journal_entry(entry, tenant: tenant.id, actor: actor)
      assert posted.status == :posted
    end

    test "viewer can read invoices but cannot write invoices or journal entries", %{
      tenant: tenant,
      viewer_actor: actor,
      invoice: invoice
    } do
      assert {:ok, result} =
               Invoice
               |> Ash.Query.filter(id == ^invoice.id)
               |> Ash.read_one(actor: actor, authorize?: true, tenant: tenant.id)

      assert result.id == invoice.id

      assert {:error, %Ash.Error.Forbidden{}} =
               invoice
               |> Ash.Changeset.for_update(:update, %{payment_status: :paid})
               |> Ash.update(actor: actor, authorize?: true, tenant: tenant.id)

      assert {:error, %Ash.Error.Forbidden{}} =
               Ledger.create_journal_entry(
                 %{
                   tenant_id: tenant.id,
                   entry_date: Date.utc_today(),
                   entry_number: "VIEW-JE-#{System.unique_integer()}"
                 },
                 tenant: tenant.id,
                 actor: actor
               )
    end

    test "member can still create and post journal entries", %{
      tenant: tenant,
      member_actor: actor
    } do
      assert {:ok, entry} =
               Ledger.create_journal_entry(
                 %{
                   tenant_id: tenant.id,
                   entry_date: Date.utc_today(),
                   entry_number: "MEMBER-JE-#{System.unique_integer()}"
                 },
                 tenant: tenant.id,
                 actor: actor
               )

      assert {:ok, posted} = Ledger.post_journal_entry(entry, tenant: tenant.id, actor: actor)
      assert posted.status == :posted
    end

    test "admin remains unrestricted", %{tenant: tenant, admin_actor: actor} do
      assert {:ok, invoice} =
               Invoice
               |> Ash.Changeset.for_create(:create, %{
                 tenant_id: tenant.id,
                 source_system: "test",
                 source_id: "inv-admin-#{System.unique_integer()}",
                 document_type: "finance.invoice",
                 currency: "USD",
                 total_amount: Decimal.new("300.00")
               })
               |> Ash.create(actor: actor, authorize?: true, tenant: tenant.id)

      assert invoice.total_amount == Decimal.new("300.00")
    end
  end
end
