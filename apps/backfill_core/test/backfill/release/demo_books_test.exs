# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

Code.require_file("../../../../../ops/demo.exs", __DIR__)

defmodule Backfill.Release.DemoBooksTest do
  use Backfill.DataCase, async: false

  import Backfill.AccountsFixtures

  alias Backfill.Accounts
  alias Backfill.COA.Templates
  alias Backfill.Domains.{Finance, Platform}
  alias Backfill.Ledger.Reports.TrialBalance
  alias Backfill.Ops.Demo
  alias Backfill.Resources.CanonicalMutation
  alias Backfill.Resources.Finance.{Customer, Expense, Invoice, SalesReceipt, Vendor, VendorBill}
  alias Backfill.Resources.Tenant
  alias Backfill.TenantsFixtures

  @tag sandbox_isolation: "REPEATABLE READ", timeout: 300_000
  test "the existing owner can switch companies and rerun without duplicating books" do
    owner = user_fixture() |> change(is_system_admin: true) |> Repo.update!()
    other = user_fixture()
    {:ok, [original]} = Accounts.list_tenant_users_for_user(owner.id)

    assert :created = Demo.install(nil)
    assert :existing = Demo.install(owner.email)
    assert {:ok, memberships} = Accounts.list_tenant_users_for_user(owner.id)
    assert length(memberships) == 2
    demo = Enum.find(memberships, &(&1.tenant.name == "Wavelength Labs"))
    assert demo.role == :admin
    assert demo.tenant.onboarding_step == :complete
    assert {:ok, [_original_only]} = Accounts.list_tenant_users_for_user(other.id)

    assert Repo.with_tenant(original.tenant_id, fn ->
             Repo.aggregate(from(i in Invoice, where: i.tenant_id == ^original.tenant_id), :count)
           end) == 0

    assert %{success: 453, failure: 0} =
             Oban.drain_queue(queue: :policy_dispatch, with_safety: false)

    report = TrialBalance.generate(demo.tenant_id, Date.utc_today())
    assert report.balanced?
    assert Decimal.equal?(report.totals.debits, "991010.30")

    Repo.with_tenant(demo.tenant_id, fn ->
      for {resource, expected} <- [
            {Customer, 15},
            {Vendor, 15},
            {Invoice, 33},
            {Expense, 207},
            {SalesReceipt, 195},
            {VendorBill, 18},
            {CanonicalMutation, 453}
          ] do
        assert Repo.aggregate(from(r in resource, where: r.tenant_id == ^demo.tenant_id), :count) ==
                 expected
      end

      assert Repo.exists?(from(i in Invoice, where: i.document_date == ^Date.utc_today()))

      refute Repo.exists?(
               from(i in Invoice, where: i.tenant_id == ^demo.tenant_id and is_nil(i.customer_id))
             )

      oldest =
        Repo.aggregate(
          from(r in SalesReceipt, where: r.tenant_id == ^demo.tenant_id),
          :min,
          :receipt_date
        )

      assert Date.beginning_of_month(oldest) ==
               Date.beginning_of_month(Date.shift(Date.utc_today(), month: -17))
    end)
  end

  @tag timeout: 300_000
  test "the original demo receives only the additional history and preserves operator edits" do
    demo = TenantsFixtures.tenant_fixture(%{slug: "wavelength-labs-demo", name: "My studio"})
    owner = user_fixture(%{tenant: demo}) |> change(is_system_admin: true) |> Repo.update!()

    viewer =
      user_fixture(%{tenant: demo, role: :viewer})
      |> change(is_system_admin: true)
      |> Repo.update!()

    {:ok, _accounts} = Templates.apply_template(demo.id, "services")

    connection =
      Platform.create_connection!(
        %{
          connector: "demo",
          connection_id: "wavelength-labs-demo",
          enabled: false,
          label: "Original demo",
          config: %{"local_setting" => true}
        },
        tenant: demo.id,
        authorize?: false
      )

    edited =
      Finance.create_canonical_customer!(
        %{
          tenant_id: demo.id,
          canonical: %{
            "source_id" => "client-1",
            "connection_id" => connection.id,
            "source_system" => "manual",
            "name" => "Renamed client",
            "currency" => "USD"
          }
        },
        tenant: demo.id,
        authorize?: false
      )

    assert :occupied = Demo.install(viewer.email)
    assert :expanded = Demo.install(owner.email)
    assert :existing = Demo.install(owner.email)

    Repo.with_tenant(demo.id, fn ->
      assert Repo.get!(Tenant, demo.id).name == "My studio"
      assert Repo.get!(Customer, edited.id).updated_at == edited.updated_at
      assert Repo.aggregate(from(c in Customer, where: c.tenant_id == ^demo.id), :count) == 13

      assert Repo.aggregate(from(m in CanonicalMutation, where: m.tenant_id == ^demo.id), :count) ==
               432

      assert Repo.reload!(connection).config == %{
               "local_setting" => true,
               "wavelength_dataset_version" => 2
             }
    end)
  end

  test "an explicit active owner is required when selection is ambiguous" do
    owner = user_fixture() |> change(is_system_admin: true) |> Repo.update!()
    user_fixture() |> change(is_system_admin: true) |> Repo.update!()
    member = user_fixture()
    assert :choose_owner = Demo.install(nil)
    assert :owner_missing = Demo.install(member.email)

    occupied = TenantsFixtures.tenant_fixture(%{slug: "wavelength-labs-demo"})
    assert :occupied = Demo.install(owner.email)

    assert Repo.with_tenant(occupied.id, fn -> Repo.get!(Tenant, occupied.id).name end) ==
             occupied.name
  end
end
