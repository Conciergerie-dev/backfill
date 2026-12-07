# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DimensionValuesLiveTest do
  use BackfillWeb.ConnCase

  # Custom dimensions routes are unlisted — these tests are skipped until re-routed
  @moduletag :skip

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger

  setup [:register_and_log_in_user]

  setup %{conn: conn, tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)

    {:ok, definition} =
      Ledger.create_dimension_definition(
        %{
          tenant_id: tenant.id,
          key: "region",
          label: "Region",
          type: :enum,
          config: %{"use_value_set" => true}
        },
        tenant: tenant.id
      )

    {:ok, conn: conn, tenant: tenant, definition: definition}
  end

  describe "index page" do
    test "renders dimension values page", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, _view, html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      assert html =~ definition.label
      assert html =~ "Manage allowed values"
      assert html =~ definition.key
      assert html =~ "New Value"
    end

    test "shows back to dimensions link", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, _view, html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      assert html =~ "Back to Dimensions"
      assert html =~ "Dimensions"
    end

    test "shows empty state when no values exist", %{
      conn: conn,
      tenant: _tenant,
      definition: definition
    } do
      {:ok, _view, html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      assert html =~ "No values defined yet"
    end
  end

  describe "creating values" do
    test "can open and close create form", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      # Open form
      html = view |> element("#toggle-create-value-btn") |> render_click()
      assert html =~ "Create Value"
      assert html =~ "value-create-value"

      # Close form
      html = view |> element("#toggle-create-value-btn") |> render_click()
      refute html =~ "value-create-value"
    end

    test "can create a value", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      view |> element("#toggle-create-value-btn") |> render_click()

      html =
        view
        |> form("#value-create-form",
          value: %{
            "value" => "us_west",
            "label" => "US West Region",
            "description" => "Western United States",
            "sort_order" => "0"
          }
        )
        |> render_submit()

      assert html =~ "Value created successfully"
      assert html =~ "us_west"
      assert html =~ "US West Region"
    end

    test "can create a hierarchical value", %{conn: conn, tenant: tenant, definition: definition} do
      # First create a parent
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

      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      view |> element("#toggle-create-value-btn") |> render_click()

      html =
        view
        |> form("#value-create-form",
          value: %{
            "value" => "us_west",
            "label" => "US West",
            "parent_id" => parent.id,
            "sort_order" => "1"
          }
        )
        |> render_submit()

      assert html =~ "Value created successfully"
      assert html =~ "us_west"
      # Should show hierarchy path
      assert html =~ "headquarters"
    end
  end

  describe "editing values" do
    setup %{tenant: tenant, definition: definition} do
      {:ok, value} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "emea",
            label: "EMEA",
            sort_order: 0
          },
          tenant: tenant.id
        )

      %{value: value}
    end

    test "can edit a value", %{conn: conn, tenant: _tenant, definition: definition, value: value} do
      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      view |> element("#edit-value-#{value.id}") |> render_click()
      assert has_element?(view, "#value-edit-label")

      view
      |> form("#value-edit-form",
        value: %{
          "label" => "Europe, Middle East & Africa",
          "description" => "Updated description",
          "sort_order" => "5"
        }
      )
      |> render_submit()

      assert has_element?(view, "#flash-group", "Value updated successfully")
      assert has_element?(view, "#value-row-#{value.id}", "Europe, Middle East & Africa")
    end

    test "can cancel editing", %{
      conn: conn,
      tenant: _tenant,
      definition: definition,
      value: value
    } do
      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      view |> element("#edit-value-#{value.id}") |> render_click()
      html = view |> element("button", "Cancel") |> render_click()

      refute html =~ "value-edit-label"
      assert html =~ "EMEA"
    end
  end

  describe "toggling active status" do
    setup %{tenant: tenant, definition: definition} do
      {:ok, value} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "apac",
            label: "Asia Pacific",
            active: true
          },
          tenant: tenant.id
        )

      %{value: value}
    end

    test "can deactivate a value", %{
      conn: conn,
      tenant: _tenant,
      definition: definition,
      value: value
    } do
      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      html = view |> element("#toggle-value-#{value.id}") |> render_click()

      assert html =~ "deactivated"
      assert html =~ "Inactive"
    end

    test "can activate a deactivated value", %{
      conn: conn,
      tenant: tenant,
      definition: definition,
      value: value
    } do
      Ledger.deactivate_dimension_value(value, tenant: tenant.id)

      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      html = view |> element("#toggle-value-#{value.id}") |> render_click()

      assert html =~ "activated"
      assert html =~ "Active"
    end
  end

  describe "deleting values" do
    setup %{tenant: tenant, definition: definition} do
      {:ok, value} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "latam",
            label: "Latin America"
          },
          tenant: tenant.id
        )

      %{value: value}
    end

    test "shows delete confirmation modal", %{
      conn: conn,
      tenant: _tenant,
      definition: definition,
      value: value
    } do
      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      html = view |> element("#delete-value-#{value.id}") |> render_click()

      assert html =~ "Delete Value"
      assert html =~ "Are you sure"
      assert html =~ value.label
    end

    test "can cancel delete", %{conn: conn, tenant: _tenant, definition: definition, value: value} do
      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      view |> element("#delete-value-#{value.id}") |> render_click()
      html = view |> element("button", "Cancel") |> render_click()

      refute html =~ "Delete Value"
      assert html =~ value.label
    end

    test "can delete value without children", %{
      conn: conn,
      tenant: _tenant,
      definition: definition,
      value: value
    } do
      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      view |> element("#delete-value-#{value.id}") |> render_click()
      html = view |> element("#confirm-delete-value-btn") |> render_click()

      assert html =~ "deleted"
      refute html =~ value.value
    end

    test "cannot delete value with children", %{
      conn: conn,
      tenant: tenant,
      definition: definition,
      value: value
    } do
      # Add a child value
      Ledger.create_dimension_value!(
        %{
          tenant_id: tenant.id,
          dimension_definition_id: definition.id,
          value: "brazil",
          label: "Brazil",
          parent_id: value.id
        },
        tenant: tenant.id
      )

      {:ok, view, _html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      view |> element("#delete-value-#{value.id}") |> render_click()
      html = view |> element("#confirm-delete-value-btn") |> render_click()

      assert html =~ "Cannot delete value with"
      assert html =~ "child value(s)"
    end
  end

  describe "hierarchical display" do
    test "displays hierarchy with proper indentation", %{
      conn: conn,
      tenant: tenant,
      definition: definition
    } do
      # Create hierarchical structure
      {:ok, hq} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "headquarters",
            label: "Headquarters"
          },
          tenant: tenant.id
        )

      {:ok, _us_west} =
        Ledger.create_dimension_value(
          %{
            tenant_id: tenant.id,
            dimension_definition_id: definition.id,
            value: "us_west",
            label: "US West",
            parent_id: hq.id
          },
          tenant: tenant.id
        )

      {:ok, _view, html} =
        live(conn, "/dimensions/custom/#{definition.id}/values")

      assert html =~ "headquarters"
      assert html =~ "us_west"
      # Should show the hierarchy path
      assert html =~ "headquarters → us_west"
    end
  end
end
