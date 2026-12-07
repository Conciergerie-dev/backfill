# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.SavedViewsTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.ListPage.SavedViews

  describe "saved_view_selector/1" do
    test "renders with required scope attribute" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents
        )

      assert html =~ "Saved Views"
      assert html =~ "dropdown"
    end

    test "shows 'No saved views' when list is empty" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          saved_views: []
        )

      assert html =~ "No saved views"
    end

    test "renders saved views in dropdown" do
      views = [
        %{id: "view-1", name: "Open Invoices", is_default: false},
        %{id: "view-2", name: "Overdue Payments", is_default: false}
      ]

      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          saved_views: views
        )

      assert html =~ "Open Invoices"
      assert html =~ "Overdue Payments"
      assert html =~ ~s(phx-click="load_saved_view")
    end

    test "highlights default view with badge" do
      views = [
        %{id: "view-1", name: "Default View", is_default: true},
        %{id: "view-2", name: "Other View", is_default: false}
      ]

      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          saved_views: views
        )

      assert html =~ "Default"
      assert html =~ "badge-primary"
    end

    test "shows selected view name in button" do
      views = [
        %{id: "view-1", name: "My Custom View", is_default: false}
      ]

      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          saved_views: views,
          selected_view_id: "view-1"
        )

      assert html =~ "My Custom View"
      assert html =~ "btn-primary"
    end

    test "shows default button style when no view selected" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          saved_views: [],
          selected_view_id: nil
        )

      assert html =~ "btn-ghost"
    end

    test "supports compact button labels below tablet widths" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          compact: true
        )

      assert html =~ "hidden md:inline"
      assert html =~ "hidden md:block"
    end

    test "includes delete button for each view" do
      views = [
        %{id: "view-1", name: "Test View", is_default: false}
      ]

      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          saved_views: views
        )

      assert html =~ ~s(phx-click="delete_saved_view")
      assert html =~ ~s(phx-value-id="view-1")
      assert html =~ "hero-trash"
    end

    test "includes 'Save Current View' button" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents
        )

      assert html =~ "Save Current View"
      assert html =~ ~s(phx-click="open_save_view_modal")
    end

    test "shows 'Clear Selection' when view is selected" do
      views = [%{id: "view-1", name: "Test", is_default: false}]

      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          saved_views: views,
          selected_view_id: "view-1"
        )

      assert html =~ "Clear Selection"
      assert html =~ ~s(phx-click="clear_saved_view")
    end

    test "hides 'Clear Selection' when no view selected" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          saved_views: [],
          selected_view_id: nil
        )

      refute html =~ "Clear Selection"
    end

    test "applies custom class" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          class: "ml-4"
        )

      assert html =~ "ml-4"
    end

    test "renders save modal when show_save_modal is true" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          show_save_modal: true
        )

      assert html =~ "Save Current View"
      assert html =~ "modal-open"
      assert html =~ ~s(name="name")
      assert html =~ ~s(name="description")
    end

    test "hides save modal when show_save_modal is false" do
      html =
        render_component(&SavedViews.saved_view_selector/1,
          scope: :documents,
          show_save_modal: false
        )

      refute html =~ "modal-open"
    end
  end

  describe "save_view_modal/1" do
    test "renders modal with form fields" do
      html =
        render_component(&SavedViews.save_view_modal/1, form: nil)

      assert html =~ "Save Current View"
      assert html =~ "View Name"
      assert html =~ "Description"
      assert html =~ "Set as default view"
    end

    test "renders name input with required attribute" do
      html =
        render_component(&SavedViews.save_view_modal/1, form: nil)

      assert html =~ ~s(name="name")
      assert html =~ "required"
    end

    test "renders description textarea" do
      html =
        render_component(&SavedViews.save_view_modal/1, form: nil)

      assert html =~ ~s(name="description")
      assert html =~ "textarea"
    end

    test "renders is_default checkbox" do
      html =
        render_component(&SavedViews.save_view_modal/1, form: nil)

      assert html =~ ~s(name="is_default")
      assert html =~ "checkbox"
    end

    test "renders cancel and save buttons" do
      html =
        render_component(&SavedViews.save_view_modal/1, form: nil)

      assert html =~ "Cancel"
      assert html =~ "Save View"
      assert html =~ ~s(phx-click="close_save_view_modal")
      assert html =~ ~s(phx-submit="save_current_view")
    end

    test "renders modal backdrop with close handler" do
      html =
        render_component(&SavedViews.save_view_modal/1, form: nil)

      assert html =~ "modal-backdrop"
      assert html =~ ~s(phx-click="close_save_view_modal")
    end

    test "renders escape key handler" do
      html =
        render_component(&SavedViews.save_view_modal/1, form: nil)

      assert html =~ ~s(phx-window-keydown="close_save_view_modal")
      assert html =~ ~s(phx-key="escape")
    end
  end
end
