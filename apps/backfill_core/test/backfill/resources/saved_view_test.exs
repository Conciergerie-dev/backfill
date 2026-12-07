# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.SavedViewTest do
  use Backfill.DataCase

  alias Backfill.Domains.Platform
  alias Backfill.Resources.SavedView

  import Backfill.TenantsFixtures
  import Backfill.SavedViewsFixtures

  describe "create_saved_view/2" do
    test "creates a saved view with valid attributes" do
      tenant = tenant_fixture()

      {:ok, view} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :documents,
            name: "Open Invoices",
            description: "All unpaid invoices",
            filters: %{"status_filter" => "open"}
          },
          tenant: tenant.id
        )

      assert view.name == "Open Invoices"
      assert view.scope == :documents
      assert view.description == "All unpaid invoices"
      assert view.filters == %{"status_filter" => "open"}
      assert view.schema_version == "v1"
      assert view.is_default == false
      assert view.shared == true
    end

    test "validates scope is one of allowed values" do
      tenant = tenant_fixture()

      {:error, error} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :invalid_scope,
            name: "Test View",
            filters: %{}
          },
          tenant: tenant.id
        )

      assert Exception.message(error) =~ "scope"
    end

    test "requires name" do
      tenant = tenant_fixture()

      {:error, error} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :documents,
            filters: %{}
          },
          tenant: tenant.id
        )

      assert Exception.message(error) =~ "name"
    end

    test "enforces unique name per scope and tenant" do
      tenant = tenant_fixture()

      {:ok, _view1} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :documents,
            name: "My View",
            filters: %{}
          },
          tenant: tenant.id
        )

      {:error, error} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :documents,
            name: "My View",
            filters: %{}
          },
          tenant: tenant.id
        )

      assert Exception.message(error) =~ "unique"
    end

    test "allows same name in different scopes" do
      tenant = tenant_fixture()

      {:ok, view1} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :documents,
            name: "My View",
            filters: %{}
          },
          tenant: tenant.id
        )

      {:ok, view2} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :invoices,
            name: "My View",
            filters: %{}
          },
          tenant: tenant.id
        )

      assert view1.scope == :documents
      assert view2.scope == :invoices
    end

    test "clears is_default on other views in the same scope" do
      tenant = tenant_fixture()

      {:ok, view1} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :documents,
            name: "View 1",
            filters: %{},
            is_default: true
          },
          tenant: tenant.id
        )

      assert view1.is_default == true

      {:ok, view2} =
        Platform.create_saved_view(
          %{
            tenant_id: tenant.id,
            scope: :documents,
            name: "View 2",
            filters: %{},
            is_default: true
          },
          tenant: tenant.id
        )

      # Reload view1
      {:ok, view1_reloaded} = Platform.get_saved_view(view1.id, tenant: tenant.id)

      assert view2.is_default == true
      assert view1_reloaded.is_default == false
    end
  end

  describe "list_saved_views_for_scope/2" do
    test "returns views for the specified scope" do
      tenant = tenant_fixture()

      saved_view_fixture(%{tenant_id: tenant.id, scope: :documents, name: "Doc View"})
      saved_view_fixture(%{tenant_id: tenant.id, scope: :invoices, name: "Invoice View"})
      saved_view_fixture(%{tenant_id: tenant.id, scope: :documents, name: "Another Doc View"})

      doc_views = Platform.list_saved_views_for_scope!(:documents, tenant: tenant.id)
      invoice_views = Platform.list_saved_views_for_scope!(:invoices, tenant: tenant.id)

      assert length(doc_views) == 2
      assert length(invoice_views) == 1

      assert Enum.all?(doc_views, &(&1.scope == :documents))
      assert Enum.all?(invoice_views, &(&1.scope == :invoices))
    end
  end

  describe "list_default_views_for_scope/2" do
    test "returns only default views for the scope" do
      tenant = tenant_fixture()

      saved_view_fixture(%{tenant_id: tenant.id, scope: :documents, name: "Non-default"})

      saved_view_fixture(%{
        tenant_id: tenant.id,
        scope: :documents,
        name: "Default",
        is_default: true
      })

      defaults = Platform.list_default_views_for_scope!(:documents, tenant: tenant.id)

      assert length(defaults) == 1
      assert hd(defaults).name == "Default"
    end
  end

  describe "update_saved_view/3" do
    test "updates view attributes" do
      tenant = tenant_fixture()
      view = saved_view_fixture(%{tenant_id: tenant.id, scope: :documents, name: "Original"})

      {:ok, updated} =
        Platform.update_saved_view(
          view,
          %{name: "Updated", filters: %{"new_filter" => "value"}},
          tenant: tenant.id
        )

      assert updated.name == "Updated"
      assert updated.filters == %{"new_filter" => "value"}
    end
  end

  describe "destroy_saved_view/2" do
    test "deletes the view" do
      tenant = tenant_fixture()
      view = saved_view_fixture(%{tenant_id: tenant.id, scope: :documents})

      assert :ok = Platform.destroy_saved_view(view, tenant: tenant.id)
      assert {:error, _} = Platform.get_saved_view(view.id, tenant: tenant.id)
    end
  end

  describe "scopes/0" do
    test "returns all valid scopes" do
      scopes = SavedView.scopes()

      assert :documents in scopes
      assert :ledger_entries in scopes
      assert :ledger_trial_balance in scopes
      assert :ledger_income_statement in scopes
      assert :ledger_balance_sheet in scopes
      assert :invoices in scopes
      assert :customers in scopes
      assert :vendors in scopes
      assert :items in scopes
      assert :credit_memos in scopes
    end
  end
end
