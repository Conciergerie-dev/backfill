# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.ClassTest do
  use Backfill.DataCase, async: true

  alias Backfill.Domains.Ledger
  alias Backfill.Resources.Finance.Class

  require Ash.Query

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()
    %{tenant: tenant}
  end

  describe "ingest action" do
    test "creates a class via ingest", %{tenant: tenant} do
      attrs = %{
        tenant_id: tenant.id,
        source_system: "qbo",
        source_id: "class-100",
        name: "Retail",
        active: true
      }

      assert {:ok, class} =
               Class
               |> Ash.Changeset.for_create(:ingest, attrs)
               |> Ash.create(tenant: tenant.id)

      assert class.name == "Retail"
      assert class.source_system == "qbo"
      assert class.source_id == "class-100"
      assert class.active == true
    end

    test "creates a sub-class with parent_id", %{tenant: tenant} do
      {:ok, parent} =
        Class
        |> Ash.Changeset.for_create(:ingest, %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "class-parent",
          name: "Retail"
        })
        |> Ash.create(tenant: tenant.id)

      {:ok, child} =
        Class
        |> Ash.Changeset.for_create(:ingest, %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "class-child",
          name: "Online",
          parent_id: parent.id,
          sub_class: true,
          fully_qualified_name: "Retail:Online"
        })
        |> Ash.create(tenant: tenant.id)

      assert child.parent_id == parent.id
      assert child.sub_class == true
      assert child.fully_qualified_name == "Retail:Online"
    end
  end

  describe "create action (manual)" do
    test "creates a class with manual source defaults", %{tenant: tenant} do
      assert {:ok, class} =
               Class
               |> Ash.Changeset.for_create(:create, %{name: "Consulting"})
               |> Ash.create(tenant: tenant.id)

      assert class.name == "Consulting"
      assert class.source_system == "manual"
      assert String.starts_with?(class.source_id, "manual_")
      assert class.tenant_id == tenant.id
      assert class.active == true
    end

    test "creates a manual sub-class with parent_id", %{tenant: tenant} do
      {:ok, parent} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Services"})
        |> Ash.create(tenant: tenant.id)

      {:ok, child} =
        Class
        |> Ash.Changeset.for_create(:create, %{
          name: "Advisory",
          parent_id: parent.id,
          fully_qualified_name: "Services:Advisory"
        })
        |> Ash.create(tenant: tenant.id)

      assert child.parent_id == parent.id
      assert child.fully_qualified_name == "Services:Advisory"
    end

    test "requires name", %{tenant: tenant} do
      assert {:error, _} =
               Class
               |> Ash.Changeset.for_create(:create, %{})
               |> Ash.create(tenant: tenant.id)
    end
  end

  describe "update action" do
    test "updates name", %{tenant: tenant} do
      {:ok, class} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Original"})
        |> Ash.create(tenant: tenant.id)

      assert {:ok, updated} =
               class
               |> Ash.Changeset.for_update(:update, %{name: "Renamed"})
               |> Ash.update(tenant: tenant.id)

      assert updated.name == "Renamed"
    end

    test "updates parent_id", %{tenant: tenant} do
      {:ok, parent} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Parent"})
        |> Ash.create(tenant: tenant.id)

      {:ok, child} =
        Class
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
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Parent"})
        |> Ash.create(tenant: tenant.id)

      {:ok, child} =
        Class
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
    test "deactivates an active class", %{tenant: tenant} do
      {:ok, class} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Active Class"})
        |> Ash.create(tenant: tenant.id)

      assert class.active == true

      assert {:ok, deactivated} =
               class
               |> Ash.Changeset.for_update(:deactivate, %{})
               |> Ash.update(tenant: tenant.id)

      assert deactivated.active == false
    end

    test "activates an inactive class", %{tenant: tenant} do
      {:ok, class} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Inactive Class", active: false})
        |> Ash.create(tenant: tenant.id)

      assert class.active == false

      assert {:ok, activated} =
               class
               |> Ash.Changeset.for_update(:activate, %{})
               |> Ash.update(tenant: tenant.id)

      assert activated.active == true
    end
  end

  describe "destroy" do
    test "destroys a class", %{tenant: tenant} do
      {:ok, class} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "To Delete"})
        |> Ash.create(tenant: tenant.id)

      assert :ok =
               class
               |> Ash.Changeset.for_destroy(:destroy)
               |> Ash.destroy(tenant: tenant.id)

      assert {:ok, []} =
               Class
               |> Ash.Query.filter(id == ^class.id)
               |> Ash.read(tenant: tenant.id)
    end
  end

  describe "read actions" do
    test "active action returns only active classes", %{tenant: tenant} do
      {:ok, _active} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Active"})
        |> Ash.create(tenant: tenant.id)

      {:ok, _inactive} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Inactive", active: false})
        |> Ash.create(tenant: tenant.id)

      {:ok, results} = Ash.read(Class, action: :active, tenant: tenant.id)

      assert length(results) == 1
      assert hd(results).name == "Active"
    end

    test "by_source returns classes for a specific source system", %{tenant: tenant} do
      {:ok, _qbo} =
        Class
        |> Ash.Changeset.for_create(:ingest, %{
          tenant_id: tenant.id,
          source_system: "qbo",
          source_id: "q1",
          name: "QBO Class"
        })
        |> Ash.create(tenant: tenant.id)

      {:ok, _manual} =
        Class
        |> Ash.Changeset.for_create(:create, %{name: "Manual Class"})
        |> Ash.create(tenant: tenant.id)

      {:ok, results} =
        Ledger.list_classes_by_source("qbo", tenant: tenant.id)

      assert length(results) == 1
      assert hd(results).source_system == "qbo"
    end
  end

  describe "domain functions" do
    test "create_class creates via manual action", %{tenant: tenant} do
      assert {:ok, class} =
               Ledger.create_class(%{name: "Domain Created"}, tenant: tenant.id)

      assert class.name == "Domain Created"
      assert class.source_system == "manual"
    end

    test "update_class updates a class", %{tenant: tenant} do
      {:ok, class} = Ledger.create_class(%{name: "Original"}, tenant: tenant.id)

      assert {:ok, updated} =
               Ledger.update_class(class, %{name: "Updated"}, tenant: tenant.id)

      assert updated.name == "Updated"
    end

    test "activate_class and deactivate_class toggle active state", %{tenant: tenant} do
      {:ok, class} = Ledger.create_class(%{name: "Toggle Me"}, tenant: tenant.id)
      assert class.active == true

      {:ok, deactivated} = Ledger.deactivate_class(class, %{}, tenant: tenant.id)
      assert deactivated.active == false

      {:ok, activated} = Ledger.activate_class(deactivated, %{}, tenant: tenant.id)
      assert activated.active == true
    end

    test "destroy_class destroys a class", %{tenant: tenant} do
      {:ok, class} = Ledger.create_class(%{name: "To Destroy"}, tenant: tenant.id)
      assert :ok = Ledger.destroy_class(class, tenant: tenant.id)
    end

    test "list_active_classes returns only active", %{tenant: tenant} do
      {:ok, _active} = Ledger.create_class(%{name: "Active"}, tenant: tenant.id)

      {:ok, inactive} = Ledger.create_class(%{name: "Inactive"}, tenant: tenant.id)
      Ledger.deactivate_class(inactive, %{}, tenant: tenant.id)

      {:ok, results} = Ledger.list_active_classes(tenant: tenant.id)

      assert length(results) == 1
      assert hd(results).name == "Active"
    end
  end
end
