# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ImportJobHistoryLiveTest do
  use BackfillWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Ash
  alias Backfill.Resources.ImportJob

  setup [:register_and_log_in_user]

  setup %{tenant: tenant} do
    Backfill.Repo.put_tenant(tenant.id)
    :ok
  end

  describe "mount and render" do
    test "renders import history page with empty state", %{conn: conn, tenant: _tenant} do
      {:ok, _view, html} = live(conn, ~p"/imports")

      assert html =~ "Import Jobs"
      assert html =~ "0 jobs"
    end

    test "renders import history page with jobs", %{conn: conn, tenant: tenant} do
      _job = insert_import_job(tenant.id, %{connector: "stripe", stream: "invoices"})

      {:ok, _view, html} = live(conn, ~p"/imports")

      assert html =~ "Import Jobs"
      assert html =~ "Stripe"
      assert html =~ "invoices"
    end

    test "auto-selects job when job_id param is provided", %{conn: conn, tenant: tenant} do
      job = insert_import_job(tenant.id, %{connector: "stripe", stream: "invoices"})

      {:ok, _view, html} = live(conn, ~p"/imports/#{job.id}")

      assert html =~ "Import Jobs"
      assert html =~ "Stripe"
      assert html =~ "invoices"
      # Should show detail panel
      assert html =~ "Details"
    end

    test "links failed count to inbox errors", %{
      conn: conn,
      tenant: tenant
    } do
      job =
        insert_import_job(tenant.id, %{
          connector: "csv_upload",
          stream: "invoices",
          items_imported: 12,
          items_failed: 3
        })

      {:ok, view, html} = live(conn, ~p"/imports/#{job.id}")

      # Items imported shows as text (no link)
      assert html =~ "Imported"
      assert html =~ "12"

      # Items failed should link to inbox with errors filter
      assert has_element?(
               view,
               ~s(#import-job-items-failed-link[href*="inbox"][href*="type=errors"][href*="status=open"][href*="import_job_id=#{job.id}"])
             )
    end

    test "shows timing breakdown and metadata when present", %{conn: conn, tenant: tenant} do
      job =
        insert_import_job(tenant.id, %{
          connector: "stripe",
          stream: "invoices",
          status: :completed,
          started_at: DateTime.add(DateTime.utc_now(), -120, :second),
          completed_at: DateTime.utc_now(),
          fetch_started_at: DateTime.add(DateTime.utc_now(), -120, :second),
          fetch_ended_at: DateTime.add(DateTime.utc_now(), -90, :second),
          transform_started_at: DateTime.add(DateTime.utc_now(), -90, :second),
          transform_ended_at: DateTime.add(DateTime.utc_now(), -30, :second),
          persist_started_at: DateTime.add(DateTime.utc_now(), -30, :second),
          persist_ended_at: DateTime.utc_now(),
          connector_version: "1.0.0",
          scheduled_for: DateTime.add(DateTime.utc_now(), -180, :second),
          config_snapshot: %{"batch_size" => 100, "job_type" => "historical"}
        })

      {:ok, _view, html} = live(conn, ~p"/imports/#{job.id}")

      assert html =~ "Timing"
      assert html =~ "Fetch"
      assert html =~ "Transform"
      assert html =~ "Persist"
    end

    test "shows error details block when available", %{conn: conn, tenant: tenant} do
      job =
        insert_import_job(tenant.id, %{
          status: :failed,
          last_error: "Something blew up",
          error_details: %{"message" => "Something blew up", "code" => "test"}
        })

      {:ok, _view, html} = live(conn, ~p"/imports/#{job.id}")

      assert html =~ "Import Error"
      assert html =~ "Something blew up"
    end

    test "shows connector dry-run preview rows", %{conn: conn, tenant: tenant} do
      job =
        insert_import_job(tenant.id, %{
          connector: "mercury",
          connection_id: "primary",
          stream: "bank_transactions",
          status: :completed,
          items_imported: 1,
          config: %{"source" => "connector_sdk", "dryRun" => true},
          config_snapshot: %{
            "lastResponse" => %{
              "dryRun" => true,
              "preview" => [
                %{
                  "status" => "observed",
                  "documentType" => "bank_transaction",
                  "sourceId" => "txn_123",
                  "payload" => %{
                    "transaction_id" => "txn_123",
                    "description" => "Mercury Coffee",
                    "amount" => "-12.34",
                    "currency" => "USD",
                    "posted_at" => "2026-06-24T00:00:00Z",
                    "transaction_type" => "credit_card_charge"
                  }
                }
              ]
            }
          }
        })

      {:ok, _view, html} = live(conn, ~p"/imports/#{job.id}")

      assert html =~ "Dry run"
      assert html =~ "Dry-run Preview"
      assert html =~ "Mercury Coffee"
      assert html =~ "USD -12.34"
      assert html =~ "credit_card_charge"
      refute html =~ ~s(href="/banking?import_job_id=#{job.id}")
    end
  end

  describe "filtering" do
    test "filters jobs by status", %{conn: conn, tenant: tenant} do
      running_job = insert_import_job(tenant.id, %{status: :running, stream: "invoices"})
      completed_job = insert_import_job(tenant.id, %{status: :completed, stream: "customers"})

      {:ok, view, _html} = live(conn, ~p"/imports")

      # Filter by running status
      _html =
        view
        |> form("form[phx-change=\"filter_change\"]", %{"status" => "running"})
        |> render_change()

      assert has_element?(view, "tr[data-id=\"#{running_job.id}\"]")
      refute has_element?(view, "tr[data-id=\"#{completed_job.id}\"]")
    end

    test "filters jobs by connector", %{conn: conn, tenant: tenant} do
      stripe_job = insert_import_job(tenant.id, %{connector: "stripe", stream: "invoices"})
      qbo_job = insert_import_job(tenant.id, %{connector: "quickbooks", stream: "invoices"})

      {:ok, view, _html} = live(conn, ~p"/imports")

      # Filter by stripe
      _html =
        view
        |> form("form[phx-change=\"filter_change\"]", %{"connector" => "stripe"})
        |> render_change()

      assert has_element?(view, "tr[data-id=\"#{stripe_job.id}\"]")
      refute has_element?(view, "tr[data-id=\"#{qbo_job.id}\"]")
    end

    test "filters jobs by stream", %{conn: conn, tenant: tenant} do
      invoice_job = insert_import_job(tenant.id, %{stream: "invoices"})
      customer_job = insert_import_job(tenant.id, %{stream: "customers"})

      {:ok, view, _html} = live(conn, ~p"/imports")

      # Filter by invoices stream
      _html =
        view
        |> form("form[phx-change=\"filter_change\"]", %{"stream" => "invoices"})
        |> render_change()

      assert has_element?(view, "tr[data-id=\"#{invoice_job.id}\"]")
      refute has_element?(view, "tr[data-id=\"#{customer_job.id}\"]")
    end

    test "clears all filters", %{conn: conn, tenant: tenant} do
      _job = insert_import_job(tenant.id, %{status: :running, stream: "invoices"})

      {:ok, view, _html} = live(conn, ~p"/imports")

      # Apply filter
      view
      |> form("form[phx-change=\"filter_change\"]", %{"status" => "running"})
      |> render_change()

      # Clear filters
      html =
        view
        |> element("button[phx-click=\"clear_filters\"]", "Clear")
        |> render_click()

      assert html =~ "invoices"
    end
  end

  describe "job selection" do
    test "clicking a job displays detail panel", %{conn: conn, tenant: tenant} do
      job = insert_import_job(tenant.id, %{connector: "stripe", stream: "invoices"})

      {:ok, view, _html} = live(conn, ~p"/imports")

      # Initially, no detail panel should be shown
      refute has_element?(view, "#import-job-detail-pane")

      # Click on the job
      html =
        view
        |> element("tr[data-id=\"#{job.id}\"]")
        |> render_click()

      # Detail panel should now be visible
      assert html =~ "Details"
    end

    test "detail pane not shown when no job selected", %{conn: conn, tenant: tenant} do
      _job = insert_import_job(tenant.id, %{stream: "invoices"})

      {:ok, view, _html} = live(conn, ~p"/imports")

      # Detail pane should not be rendered when no job is selected
      refute has_element?(view, "#import-job-detail-pane")
    end
  end

  describe "job controls" do
    test "pause button pauses running job", %{conn: conn, tenant: tenant} do
      job = insert_import_job(tenant.id, %{status: :running})

      {:ok, view, _html} = live(conn, ~p"/imports/#{job.id}")

      # Click pause button
      html =
        view
        |> element("button[phx-click=\"pause\"]", "Pause")
        |> render_click()

      assert html =~ "Import job paused successfully"
    end

    test "resume button resumes paused job", %{conn: conn, tenant: tenant} do
      job = insert_import_job(tenant.id, %{status: :paused})

      {:ok, view, _html} = live(conn, ~p"/imports/#{job.id}")

      # Click resume button
      html =
        view
        |> element("button[phx-click=\"resume\"]", "Resume")
        |> render_click()

      assert html =~ "Import job resumed successfully"
    end

    test "cancel button cancels job", %{conn: conn, tenant: tenant} do
      job = insert_import_job(tenant.id, %{status: :running})

      {:ok, view, _html} = live(conn, ~p"/imports/#{job.id}")

      # Click cancel button
      html =
        view
        |> element("button[phx-click=\"cancel\"]", "Cancel")
        |> render_click()

      assert html =~ "Import job cancelled successfully"
    end

    test "refresh button updates job data", %{conn: conn, tenant: tenant} do
      job = insert_import_job(tenant.id, %{status: :running})

      {:ok, view, _html} = live(conn, ~p"/imports/#{job.id}")

      # Click refresh button
      view
      |> element("button[phx-click=\"refresh\"]")
      |> render_click()

      # Should re-render without errors
      assert has_element?(view, "tbody#job-list")
    end
  end

  describe "pagination" do
    test "shows pagination for many jobs and can navigate", %{conn: conn, tenant: tenant} do
      # Create 25 jobs (more than one page of 20)
      for i <- 1..25 do
        insert_import_job(tenant.id, %{stream: "job_#{i}"})
      end

      {:ok, view, html} = live(conn, ~p"/imports")

      # Should see job list
      assert html =~ "job"
      assert has_element?(view, "tbody#job-list")

      # Navigate to next page using the button
      _html =
        view
        |> element(~s(button[phx-click="next_page"]))
        |> render_click()

      # Should still render successfully
      assert has_element?(view, "tbody#job-list")
    end
  end

  describe "real-time updates" do
    test "receives progress updates for running jobs", %{conn: conn, tenant: tenant} do
      job = insert_import_job(tenant.id, %{status: :running})

      {:ok, view, _html} = live(conn, ~p"/imports/#{job.id}")

      # Simulate progress update from PubSub
      send(
        view.pid,
        {:import_progress, job.id, %{items_imported: 100, progress_percent: 50.0}}
      )

      # Should update the UI
      html = render(view)
      assert html =~ "100"
      assert html =~ "50.0"
    end
  end

  describe "status badges and labels" do
    test "displays correct status badge for each status", %{conn: conn, tenant: tenant} do
      statuses = [:pending, :running, :paused, :completed, :failed, :cancelled]

      for status <- statuses do
        _job = insert_import_job(tenant.id, %{status: status, stream: "#{status}_job"})
      end

      {:ok, _view, html} = live(conn, ~p"/imports")

      # Check each status label appears
      assert html =~ "Pending"
      assert html =~ "Running"
      assert html =~ "Paused"
      assert html =~ "Completed"
      assert html =~ "Failed"
      assert html =~ "Cancelled"
    end
  end

  # Helper function to create import jobs for testing
  defp insert_import_job(tenant_id, attrs) do
    # Split attrs into create and update fields
    create_fields = [
      :connector,
      :connection_id,
      :stream,
      :job_type,
      :batch_size,
      :config,
      :config_snapshot,
      :schedule,
      :scheduled_for
    ]

    {create_attrs, update_attrs} =
      attrs
      |> Enum.into(%{})
      |> Map.split(create_fields)

    # Set defaults for create
    create_defaults = %{
      connector: "stripe",
      connection_id: "main",
      stream: "invoices",
      job_type: :historical,
      batch_size: 100
    }

    create_attrs = Map.merge(create_defaults, create_attrs)

    # Create the job
    job = Ash.create!(ImportJob, create_attrs, tenant: tenant_id)

    # Update with status and progress fields if provided
    if map_size(update_attrs) > 0 do
      Ash.update!(job, update_attrs, tenant: tenant_id)
    else
      job
    end
  end
end
