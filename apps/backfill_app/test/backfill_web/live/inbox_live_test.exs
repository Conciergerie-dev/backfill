# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLiveTest do
  @moduledoc """
  LiveView tests for the Inbox page — mount, filtering, task actions, and navigation.
  """
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.Domains.Inbox

  setup :register_and_log_in_user

  defp create_task!(tenant, attrs) do
    defaults = %{
      tenant_id: tenant.id,
      task_type: :import_error,
      title: "Test task #{System.unique_integer([:positive])}",
      description: "A test task"
    }

    {:ok, task} = Inbox.create_task(Map.merge(defaults, attrs), tenant: tenant.id)
    task
  end

  describe "mount" do
    test "renders inbox page", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/inbox")
      assert html =~ "Finance Inbox"
    end

    test "renders with empty task list", %{conn: conn} do
      {:ok, _view, html} = live(conn, ~p"/inbox")
      # Page should render without error even with no tasks
      assert html =~ "Finance Inbox"
    end
  end

  describe "task rendering" do
    test "displays inbox tasks", %{conn: conn, tenant: tenant} do
      create_task!(tenant, %{title: "Review invoice import error"})

      {:ok, _view, html} = live(conn, ~p"/inbox")
      assert html =~ "Review invoice import error"
    end

    test "displays multiple task types", %{conn: conn, tenant: tenant} do
      create_task!(tenant, %{
        task_type: :import_error,
        title: "Failed invoice import"
      })

      create_task!(tenant, %{
        task_type: :policy_failure,
        title: "Journal entry creation failed"
      })

      {:ok, _view, html} = live(conn, ~p"/inbox")
      assert html =~ "Failed invoice import"
      assert html =~ "Journal entry creation failed"
    end
  end

  describe "handle_params / type filtering" do
    test "filters by errors type", %{conn: conn, tenant: tenant} do
      create_task!(tenant, %{task_type: :import_error, title: "Import error task"})
      create_task!(tenant, %{task_type: :policy_failure, title: "Policy failure task"})

      {:ok, view, _html} = live(conn, ~p"/inbox?type=errors")

      html = render(view)
      assert html =~ "Import error task"
      assert html =~ "Policy failure task"
    end

    test "errors type filter shows error tasks", %{conn: conn, tenant: tenant} do
      create_task!(tenant, %{task_type: :import_error, title: "Quarantine error"})

      {:ok, _view, html} = live(conn, ~p"/inbox?type=errors")
      assert html =~ "Finance Inbox"
      assert html =~ "Quarantine error"
    end
  end

  describe "status filtering" do
    test "shows open tasks by default", %{conn: conn, tenant: tenant} do
      create_task!(tenant, %{title: "Open task", status: :open})

      resolved_task = create_task!(tenant, %{title: "Resolved task"})

      Inbox.resolve_task(resolved_task, %{resolution_notes: "done"}, tenant: tenant.id)

      {:ok, _view, html} = live(conn, ~p"/inbox")
      assert html =~ "Open task"
      refute html =~ "Resolved task"
    end

    test "shows resolved tasks with status=resolved param", %{conn: conn, tenant: tenant} do
      task = create_task!(tenant, %{title: "Will be resolved"})

      Inbox.resolve_task(task, %{resolution_notes: "done"}, tenant: tenant.id)

      {:ok, _view, html} = live(conn, ~p"/inbox?status=resolved")
      assert html =~ "Will be resolved"
    end

    test "shows all tasks with status=all param", %{conn: conn, tenant: tenant} do
      create_task!(tenant, %{title: "Open one"})

      dismissed_task = create_task!(tenant, %{title: "Dismissed one"})

      Inbox.dismiss_task(dismissed_task, %{resolution_notes: "nope"}, tenant: tenant.id)

      {:ok, _view, html} = live(conn, ~p"/inbox?status=all")
      assert html =~ "Open one"
      assert html =~ "Dismissed one"
    end
  end

  describe "resolve event" do
    test "resolves a task and shows flash", %{conn: conn, tenant: tenant} do
      task = create_task!(tenant, %{title: "Task to resolve"})

      {:ok, view, _html} = live(conn, ~p"/inbox")

      html = render_click(view, "resolve", %{"id" => task.id})
      assert html =~ "Task resolved"
    end
  end

  describe "dismiss event" do
    test "dismisses a task and shows flash", %{conn: conn, tenant: tenant} do
      task = create_task!(tenant, %{title: "Task to dismiss"})

      {:ok, view, _html} = live(conn, ~p"/inbox")

      html = render_click(view, "dismiss", %{"id" => task.id})
      assert html =~ "Task dismissed"
    end
  end

  describe "search filtering" do
    test "filters tasks by search term", %{conn: conn, tenant: tenant} do
      create_task!(tenant, %{title: "Invoice import failed"})
      create_task!(tenant, %{title: "Payment reconciliation error"})

      {:ok, view, _html} = live(conn, ~p"/inbox")

      html = render_click(view, "filter_change", %{"search" => "Invoice"})

      assert html =~ "Invoice import failed"
      refute html =~ "Payment reconciliation error"
    end
  end

  describe "task selection" do
    test "selecting a task shows detail pane", %{conn: conn, tenant: tenant} do
      task = create_task!(tenant, %{title: "Selectable task", description: "Detail content here"})

      {:ok, view, _html} = live(conn, ~p"/inbox")

      render_click(view, "select_record", %{"id" => task.id})

      html = render(view)
      assert html =~ "Selectable task"
    end
  end

  describe "reopen event" do
    test "reopens a resolved task", %{conn: conn, tenant: tenant} do
      task = create_task!(tenant, %{title: "Reopenable task"})
      {:ok, resolved} = Inbox.resolve_task(task, %{resolution_notes: "done"}, tenant: tenant.id)

      {:ok, view, _html} = live(conn, ~p"/inbox?status=resolved")

      html = render_click(view, "reopen", %{"id" => resolved.id})
      assert html =~ "Task re-opened"
    end
  end
end
