# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DimensionDefinitionsLiveTest do
  use BackfillWeb.ConnCase

  # Custom dimensions routes are unlisted — these tests are skipped until re-routed
  @moduletag :skip

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Ledger

  setup [:register_and_log_in_user]

  setup %{conn: conn, tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)

    {:ok, conn: conn, tenant: tenant}
  end

  describe "index page" do
    test "renders dimension definitions page", %{conn: conn, tenant: _tenant} do
      {:ok, _view, html} = live(conn, "/dimensions/custom")

      assert html =~ "Dimensions"
      assert html =~ "Define dimension keys for slicing"
      assert html =~ "New Dimension"
    end

    test "shows empty state when no dimensions exist", %{conn: conn, tenant: _tenant} do
      {:ok, _view, html} = live(conn, "/dimensions/custom")

      assert html =~ "No dimensions defined yet"
    end
  end

  describe "creating definitions" do
    test "can open and close create form", %{conn: conn, tenant: _tenant} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      # Open form
      html = view |> element("#toggle-create-form-btn") |> render_click()
      assert html =~ "Create Dimension"
      assert html =~ "dimension-create-key"

      # Close form
      html = view |> element("#toggle-create-form-btn") |> render_click()
      refute html =~ "dimension-create-key"
    end

    test "can create a dimension definition", %{conn: conn, tenant: _tenant} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      # Open form
      view |> element("#toggle-create-form-btn") |> render_click()

      # Submit form
      html =
        view
        |> form("#dimension-create-form",
          dimension: %{
            "key" => "cost_center",
            "label" => "Cost Center",
            "description" => "Department cost center code",
            "type" => "string",
            "sort_order" => "0"
          }
        )
        |> render_submit()

      assert html =~ "Dimension definition created"
      assert html =~ "cost_center"
      assert html =~ "Cost Center"
    end

    test "shows validation error for invalid key", %{conn: conn, tenant: _tenant} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      view |> element("#toggle-create-form-btn") |> render_click()

      html =
        view
        |> form("#dimension-create-form",
          dimension: %{
            "key" => "Invalid-Key",
            "label" => "Invalid",
            "type" => "string"
          }
        )
        |> render_submit()

      assert html =~ "Unable to create"
    end

    test "can create enum dimension with required scopes", %{conn: conn, tenant: _tenant} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      view |> element("#toggle-create-form-btn") |> render_click()

      html =
        view
        |> form("#dimension-create-form",
          dimension: %{
            "key" => "region",
            "label" => "Region",
            "type" => "enum",
            "required_scopes" => ["invoice", "vendor_bill"],
            "use_value_set" => "true",
            "sort_order" => "1"
          }
        )
        |> render_submit()

      assert html =~ "Dimension definition created"
      assert html =~ "region"
      assert html =~ "Enum"
      assert html =~ "invoice"
      assert html =~ "vendor_bill"
    end
  end

  describe "editing definitions" do
    setup %{tenant: tenant} do
      {:ok, definition} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "department",
            label: "Department",
            type: :string,
            sort_order: 0
          },
          tenant: tenant.id
        )

      %{definition: definition}
    end

    test "can edit a dimension definition", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      # Click edit
      html = view |> element("#edit-dimension-#{definition.id}") |> render_click()
      assert html =~ "dimension-edit-label"

      # Submit update
      html =
        view
        |> form("#dimension-edit-form",
          dimension: %{
            "label" => "Updated Department",
            "description" => "New description",
            "sort_order" => "5"
          }
        )
        |> render_submit()

      assert html =~ "Dimension definition updated"
      assert html =~ "Updated Department"
    end

    test "can cancel editing", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      view |> element("#edit-dimension-#{definition.id}") |> render_click()
      html = view |> element("button", "Cancel") |> render_click()

      refute html =~ "dimension-edit-label"
      assert html =~ "Department"
    end
  end

  describe "toggling active status" do
    setup %{tenant: tenant} do
      {:ok, definition} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "project",
            label: "Project",
            type: :string,
            active: true
          },
          tenant: tenant.id
        )

      %{definition: definition}
    end

    test "can deactivate a dimension", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      html = view |> element("#toggle-dimension-#{definition.id}") |> render_click()

      assert html =~ "deactivated"
      assert html =~ "Inactive"
    end

    test "can activate a deactivated dimension", %{
      conn: conn,
      tenant: tenant,
      definition: definition
    } do
      Ledger.deactivate_dimension_definition(definition, tenant: tenant.id)

      {:ok, view, _html} = live(conn, "/dimensions/custom")

      html = view |> element("#toggle-dimension-#{definition.id}") |> render_click()

      assert html =~ "activated"
      assert html =~ "Active"
    end
  end

  describe "deleting definitions" do
    setup %{tenant: tenant} do
      {:ok, definition} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "location",
            label: "Location",
            type: :string
          },
          tenant: tenant.id
        )

      %{definition: definition}
    end

    test "shows delete confirmation modal", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      html = view |> element("#delete-dimension-#{definition.id}") |> render_click()

      assert html =~ "Delete Dimension"
      assert html =~ "Are you sure"
      assert html =~ definition.label
    end

    test "can cancel delete", %{conn: conn, tenant: _tenant, definition: definition} do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      view |> element("#delete-dimension-#{definition.id}") |> render_click()
      html = view |> element("button", "Cancel") |> render_click()

      refute html =~ "Delete Dimension"
      assert html =~ definition.label
    end

    test "can delete dimension without values", %{
      conn: conn,
      tenant: _tenant,
      definition: definition
    } do
      {:ok, view, _html} = live(conn, "/dimensions/custom")

      view |> element("#delete-dimension-#{definition.id}") |> render_click()
      html = view |> element("#confirm-delete-btn") |> render_click()

      assert html =~ "deleted"
      refute html =~ definition.key
    end

    test "cannot delete dimension with values", %{
      conn: conn,
      tenant: tenant,
      definition: definition
    } do
      # Add a value
      Ledger.create_dimension_value!(
        %{
          tenant_id: tenant.id,
          dimension_definition_id: definition.id,
          value: "us",
          label: "United States"
        },
        tenant: tenant.id
      )

      {:ok, view, _html} = live(conn, "/dimensions/custom")

      view |> element("#delete-dimension-#{definition.id}") |> render_click()
      html = view |> element("#confirm-delete-btn") |> render_click()

      assert html =~ "Cannot delete dimension with"
      assert html =~ "value(s)"
    end
  end

  describe "enum dimensions with values link" do
    test "shows values link for enum dimensions", %{conn: conn, tenant: tenant} do
      {:ok, _definition} =
        Ledger.create_dimension_definition(
          %{
            tenant_id: tenant.id,
            key: "category",
            label: "Category",
            type: :enum
          },
          tenant: tenant.id
        )

      {:ok, _view, html} = live(conn, "/dimensions/custom")

      assert html =~ "Values"
      assert html =~ "/dimensions/"
      assert html =~ "/values"
    end
  end
end
