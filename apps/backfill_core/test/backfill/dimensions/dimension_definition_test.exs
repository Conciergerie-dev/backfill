# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DimensionDefinitionTest do
  use Backfill.DataCase

  alias Ash
  alias Backfill.Domains.{Ledger, Platform}
  alias Backfill.Repo

  setup do
    tenant_id = Ecto.UUID.generate()
    Repo.put_tenant(tenant_id)

    tenant =
      Platform.create_tenant!(%{
        id: tenant_id,
        name: "Dimensions Tenant",
        slug: "dimensions-tenant"
      })

    Repo.clear_tenant()

    {:ok, tenant: tenant}
  end

  describe "DimensionDefinition resource" do
    test "can create a basic dimension definition", %{tenant: tenant} do
      {:ok, definition} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "cost_center",
            label: "Cost Center",
            type: :string
          },
          tenant: tenant.id
        )

      assert definition.key == "cost_center"
      assert definition.label == "Cost Center"
      assert definition.type == :string
      assert definition.active == true
      assert definition.required_scopes == []
    end

    test "can create an enum dimension with required scopes", %{tenant: tenant} do
      {:ok, definition} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "department",
            label: "Department",
            type: :enum,
            required_scopes: ["vendor_bill", "journal_entry"],
            config: %{"use_value_set" => true, "allow_custom" => false}
          },
          tenant: tenant.id
        )

      assert definition.type == :enum
      assert definition.required_scopes == ["vendor_bill", "journal_entry"]
      assert definition.config["use_value_set"] == true
    end

    test "enforces unique key per tenant", %{tenant: tenant} do
      {:ok, _} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "project", label: "Project"},
          tenant: tenant.id
        )

      {:error, _} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "project", label: "Project Again"},
          tenant: tenant.id
        )
    end

    test "validates key format - must start with lowercase letter", %{tenant: tenant} do
      {:error, _} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "1invalid", label: "Invalid Key"},
          tenant: tenant.id
        )

      {:error, _} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "Invalid", label: "Invalid Key"},
          tenant: tenant.id
        )

      {:ok, _} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "valid_key_123", label: "Valid Key"},
          tenant: tenant.id
        )
    end

    test "validates required_scopes contains only valid scopes", %{tenant: tenant} do
      {:error, _} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "test",
            label: "Test",
            required_scopes: ["invalid_scope"]
          },
          tenant: tenant.id
        )

      {:ok, _} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "valid_scopes",
            label: "Valid Scopes",
            required_scopes: ["invoice", "payment", "all"]
          },
          tenant: tenant.id
        )
    end

    test "can list active dimension definitions", %{tenant: tenant} do
      {:ok, active} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "active_dim", label: "Active", active: true},
          tenant: tenant.id
        )

      {:ok, _inactive} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "inactive_dim", label: "Inactive", active: false},
          tenant: tenant.id
        )

      {:ok, active_list} = Ledger.list_active_dimension_definitions(tenant: tenant.id)

      assert length(active_list) == 1
      assert hd(active_list).id == active.id
    end

    test "can find dimension definition by key", %{tenant: tenant} do
      {:ok, created} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "findable", label: "Findable"},
          tenant: tenant.id
        )

      {:ok, [found]} = Ledger.get_dimension_definition_by_key("findable", tenant: tenant.id)

      assert found.id == created.id
    end

    test "can list dimensions required for a scope", %{tenant: tenant} do
      {:ok, _} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "required_for_invoice",
            label: "Required for Invoice",
            required_scopes: ["invoice"]
          },
          tenant: tenant.id
        )

      {:ok, _} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "required_for_all",
            label: "Required for All",
            required_scopes: ["all"]
          },
          tenant: tenant.id
        )

      {:ok, _} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "optional",
            label: "Optional",
            required_scopes: []
          },
          tenant: tenant.id
        )

      {:ok, required} = Ledger.list_dimensions_required_for_scope("invoice", tenant: tenant.id)

      assert length(required) == 2
      keys = Enum.map(required, & &1.key)
      assert "required_for_invoice" in keys
      assert "required_for_all" in keys
      refute "optional" in keys
    end

    test "can activate and deactivate dimensions", %{tenant: tenant} do
      {:ok, definition} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant.id, key: "toggleable", label: "Toggleable"},
          tenant: tenant.id
        )

      assert definition.active == true

      {:ok, deactivated} = Ledger.deactivate_dimension_definition(definition, tenant: tenant.id)
      assert deactivated.active == false

      {:ok, reactivated} = Ledger.activate_dimension_definition(deactivated, tenant: tenant.id)
      assert reactivated.active == true
    end
  end

  describe "DimensionValue resource" do
    setup %{tenant: tenant} do
      {:ok, definition} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "location",
            label: "Location",
            type: :enum,
            config: %{"use_value_set" => true}
          },
          tenant: tenant.id
        )

      {:ok, definition: definition}
    end

    test "can create dimension values", %{tenant: tenant, definition: definition} do
      {:ok, value} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "us_west",
            label: "US West Region"
          },
          tenant: tenant.id
        )

      assert value.value == "us_west"
      assert value.label == "US West Region"
      assert value.active == true
      assert value.depth == 0
    end

    test "enforces unique value within definition", %{tenant: tenant, definition: definition} do
      {:ok, _} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "unique_value",
            label: "Unique"
          },
          tenant: tenant.id
        )

      {:error, _} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "unique_value",
            label: "Duplicate"
          },
          tenant: tenant.id
        )
    end

    test "can create hierarchical values with parent_id", %{
      tenant: tenant,
      definition: definition
    } do
      {:ok, parent} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "headquarters",
            label: "Headquarters"
          },
          tenant: tenant.id
        )

      {:ok, child} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "us_west",
            label: "US West",
            parent_id: parent.id
          },
          tenant: tenant.id
        )

      assert child.parent_id == parent.id
      assert child.depth == 1
      assert child.path == ["headquarters", "us_west"]
      assert parent.path == ["headquarters"]
      assert parent.depth == 0
    end

    test "can list values for a definition", %{tenant: tenant, definition: definition} do
      {:ok, _v1} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "value_1",
            label: "Value 1"
          },
          tenant: tenant.id
        )

      {:ok, _v2} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "value_2",
            label: "Value 2"
          },
          tenant: tenant.id
        )

      {:ok, values} =
        Ledger.list_dimension_values_for_definition(definition.id, tenant: tenant.id)

      assert length(values) == 2
    end

    test "can list root values (no parent)", %{tenant: tenant, definition: definition} do
      {:ok, parent} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "root",
            label: "Root"
          },
          tenant: tenant.id
        )

      {:ok, _child} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "child",
            label: "Child",
            parent_id: parent.id
          },
          tenant: tenant.id
        )

      {:ok, roots} = Ledger.list_root_dimension_values(definition.id, tenant: tenant.id)

      assert length(roots) == 1
      assert hd(roots).value == "root"
    end

    test "can get value by value string", %{tenant: tenant, definition: definition} do
      {:ok, created} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "findable",
            label: "Findable"
          },
          tenant: tenant.id
        )

      {:ok, [found]} =
        Ledger.get_dimension_value_by_value(definition.id, "findable", tenant: tenant.id)

      assert found.id == created.id
    end

    test "can activate and deactivate values", %{tenant: tenant, definition: definition} do
      {:ok, value} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "toggleable",
            label: "Toggleable"
          },
          tenant: tenant.id
        )

      assert value.active == true

      {:ok, deactivated} = Ledger.deactivate_dimension_value(value, tenant: tenant.id)
      assert deactivated.active == false

      {:ok, reactivated} = Ledger.activate_dimension_value(deactivated, tenant: tenant.id)
      assert reactivated.active == true
    end
  end

  describe "tenant isolation" do
    test "dimensions are isolated between tenants" do
      tenant1_id = Ecto.UUID.generate()
      tenant2_id = Ecto.UUID.generate()

      tenant1 =
        Platform.create_tenant!(%{id: tenant1_id, name: "Tenant 1", slug: "tenant-1"},
          tenant: tenant1_id
        )

      tenant2 =
        Platform.create_tenant!(%{id: tenant2_id, name: "Tenant 2", slug: "tenant-2"},
          tenant: tenant2_id
        )

      {:ok, def1} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant1.id, key: "shared_key", label: "Tenant 1 Dimension"},
          tenant: tenant1.id
        )

      {:ok, def2} =
        Ledger.create_dimension_definition(
          %{tenant_id: tenant2.id, key: "shared_key", label: "Tenant 2 Dimension"},
          tenant: tenant2.id
        )

      # Different IDs
      assert def1.id != def2.id

      # Each tenant sees only their own dimension
      {:ok, [found1]} = Ledger.get_dimension_definition_by_key("shared_key", tenant: tenant1.id)
      {:ok, [found2]} = Ledger.get_dimension_definition_by_key("shared_key", tenant: tenant2.id)

      assert found1.id == def1.id
      assert found2.id == def2.id
      assert found1.label == "Tenant 1 Dimension"
      assert found2.label == "Tenant 2 Dimension"
    end
  end
end
