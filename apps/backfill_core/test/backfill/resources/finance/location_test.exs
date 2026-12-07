# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.LocationTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Ledger
  alias Backfill.Resources.Finance.Location

  require Ash.Query

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()
    %{tenant: tenant}
  end

  describe "ingest action" do
    test "creates a location via ingest", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "qbo",
        source_id: "dept-100",
        name: "Engineering",
        active: true
      }

      assert {:ok, location} =
               Location
               |> Ash.Changeset.for_create(:ingest, attrs)
               |> Ash.create(tenant: tenant.id)

      assert location.name == "Engineering"
      assert location.source_system == "qbo"
      assert location.source_id == "dept-100"
      assert location.active == true
    end

    test "creates a sub-location with parent_id", %{tenant: tenant} do
      {:ok, parent} =
        Location
        |> Ash.Changeset.for_create(:ingest, %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "dept-parent",
          name: "Engineering"
        })
        |> Ash.create(tenant: tenant.id)

      {:ok, child} =
        Location
        |> Ash.Changeset.for_create(:ingest, %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "dept-child",
          name: "Frontend",
          parent_id: parent.id,
          sub_location: true,
          fully_qualified_name: "Engineering:Frontend"
        })
        |> Ash.create(tenant: tenant.id)

      assert child.parent_id == parent.id
      assert child.sub_location == true
      assert child.fully_qualified_name == "Engineering:Frontend"
    end
  end

  describe "create action (manual)" do
    test "creates a location with manual source defaults", %{tenant: tenant} do
      assert {:ok, location} =
               Location
               |> Ash.Changeset.for_create(:create, %{name: "Marketing"})
               |> Ash.create(tenant: tenant.id)

      assert location.name == "Marketing"
      assert location.source_system == "manual"
      assert String.starts_with?(location.source_id, "manual_")
      assert location.tenant_id == tenant.id
      assert location.active == true
    end

    test "creates a manual sub-location with parent_id", %{tenant: tenant} do
      {:ok, parent} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Operations"})
        |> Ash.create(tenant: tenant.id)

      {:ok, child} =
        Location
        |> Ash.Changeset.for_create(:create, %{
          name: "Logistics",
          parent_id: parent.id,
          fully_qualified_name: "Operations:Logistics"
        })
        |> Ash.create(tenant: tenant.id)

      assert child.parent_id == parent.id
      assert child.fully_qualified_name == "Operations:Logistics"
    end

    test "requires name", %{tenant: tenant} do
      assert {:error, _} =
               Location
               |> Ash.Changeset.for_create(:create, %{})
               |> Ash.create(tenant: tenant.id)
    end
  end

  describe "update action" do
    test "updates name", %{tenant: tenant} do
      {:ok, location} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Original"})
        |> Ash.create(tenant: tenant.id)

      assert {:ok, updated} =
               location
               |> Ash.Changeset.for_update(:update, %{name: "Renamed"})
               |> Ash.update(tenant: tenant.id)

      assert updated.name == "Renamed"
    end

    test "updates parent_id", %{tenant: tenant} do
      {:ok, parent} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Parent"})
        |> Ash.create(tenant: tenant.id)

      {:ok, child} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Child"})
        |> Ash.create(tenant: tenant.id)

      assert {:ok, updated} =
               child
               |> Ash.Changeset.for_update(:update, %{parent_id: parent.id})
               |> Ash.update(tenant: tenant.id)

      assert updated.parent_id == parent.id
    end

    test "clears parent_id (promote to root)", %{tenant: tenant} do
      {:ok, parent} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Parent"})
        |> Ash.create(tenant: tenant.id)

      {:ok, child} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Child", parent_id: parent.id})
        |> Ash.create(tenant: tenant.id)

      assert {:ok, updated} =
               child
               |> Ash.Changeset.for_update(:update, %{parent_id: nil})
               |> Ash.update(tenant: tenant.id)

      assert is_nil(updated.parent_id)
    end
  end

  describe "activate/deactivate" do
    test "deactivates an active location", %{tenant: tenant} do
      {:ok, location} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Active Location"})
        |> Ash.create(tenant: tenant.id)

      assert location.active == true

      assert {:ok, deactivated} =
               location
               |> Ash.Changeset.for_update(:deactivate, %{})
               |> Ash.update(tenant: tenant.id)

      assert deactivated.active == false
    end

    test "activates an inactive location", %{tenant: tenant} do
      {:ok, location} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Inactive Location", active: false})
        |> Ash.create(tenant: tenant.id)

      assert location.active == false

      assert {:ok, activated} =
               location
               |> Ash.Changeset.for_update(:activate, %{})
               |> Ash.update(tenant: tenant.id)

      assert activated.active == true
    end
  end

  describe "destroy" do
    test "destroys a location", %{tenant: tenant} do
      {:ok, location} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "To Delete"})
        |> Ash.create(tenant: tenant.id)

      assert :ok =
               location
               |> Ash.Changeset.for_destroy(:destroy)
               |> Ash.destroy(tenant: tenant.id)

      assert {:ok, []} =
               Location
               |> Ash.Query.filter(id == ^location.id)
               |> Ash.read(tenant: tenant.id)
    end
  end

  describe "read actions" do
    test "active action returns only active locations", %{tenant: tenant} do
      {:ok, _active} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Active"})
        |> Ash.create(tenant: tenant.id)

      {:ok, _inactive} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Inactive", active: false})
        |> Ash.create(tenant: tenant.id)

      {:ok, results} = Ash.read(Location, action: :active, tenant: tenant.id)

      assert length(results) == 1
      assert hd(results).name == "Active"
    end

    test "by_source returns locations for a specific source system", %{tenant: tenant} do
      {:ok, _qbo} =
        Location
        |> Ash.Changeset.for_create(:ingest, %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "d1",
          name: "QBO Location"
        })
        |> Ash.create(tenant: tenant.id)

      {:ok, _manual} =
        Location
        |> Ash.Changeset.for_create(:create, %{name: "Manual Location"})
        |> Ash.create(tenant: tenant.id)

      {:ok, results} =
        Ledger.list_locations_by_source("qbo", tenant: tenant.id)

      assert length(results) == 1
      assert hd(results).source_system == "qbo"
    end
  end

  describe "domain functions" do
    test "create_location creates via manual action", %{tenant: tenant} do
      assert {:ok, location} =
               Ledger.create_location(%{name: "Domain Created"}, tenant: tenant.id)

      assert location.name == "Domain Created"
      assert location.source_system == "manual"
    end

    test "update_location updates a location", %{tenant: tenant} do
      {:ok, location} = Ledger.create_location(%{name: "Original"}, tenant: tenant.id)

      assert {:ok, updated} =
               Ledger.update_location(location, %{name: "Updated"}, tenant: tenant.id)

      assert updated.name == "Updated"
    end

    test "activate_location and deactivate_location toggle active state", %{tenant: tenant} do
      {:ok, location} = Ledger.create_location(%{name: "Toggle Me"}, tenant: tenant.id)
      assert location.active == true

      {:ok, deactivated} = Ledger.deactivate_location(location, %{}, tenant: tenant.id)
      assert deactivated.active == false

      {:ok, activated} = Ledger.activate_location(deactivated, %{}, tenant: tenant.id)
      assert activated.active == true
    end

    test "destroy_location destroys a location", %{tenant: tenant} do
      {:ok, location} = Ledger.create_location(%{name: "To Destroy"}, tenant: tenant.id)
      assert :ok = Ledger.destroy_location(location, tenant: tenant.id)
    end

    test "list_active_locations returns only active", %{tenant: tenant} do
      {:ok, _active} = Ledger.create_location(%{name: "Active"}, tenant: tenant.id)

      {:ok, inactive} = Ledger.create_location(%{name: "Inactive"}, tenant: tenant.id)
      Ledger.deactivate_location(inactive, %{}, tenant: tenant.id)

      {:ok, results} = Ledger.list_active_locations(tenant: tenant.id)

      assert length(results) == 1
      assert hd(results).name == "Active"
    end
  end
end
