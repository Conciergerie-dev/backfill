# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.RecordPageTest do
  use ExUnit.Case, async: false

  import Phoenix.LiveViewTest

  alias BackfillWeb.Components.RecordPage

  describe "record_page/1" do
    test "renders header with display_id and status" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          status: "posted",
          source: "stripe"
        })

      assert html =~ "INV-1001"
      assert html =~ "Posted"
      assert html =~ "Stripe"
    end

    test "renders mobile dropdown and desktop tabs" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          include_ledger: true,
          include_related: true,
          include_activity: true
        })

      assert html =~ ~s(phx-change="change_tab")
      assert html =~ ~s(id="record-page-tab-switcher-invoice")
      assert html =~ ~s(name="tab")
      assert html =~ "lg:hidden"
      assert html =~ "relative hidden"
      assert html =~ "overflow-x-auto overflow-y-hidden"
      assert html =~ "lg:block"
      assert html =~ ~s(phx-value-tab="overview")
      assert html =~ "Overview"
      refute html =~ "Versions"
      assert html =~ "Journal Entries"
      refute html =~ ~s(phx-value-tab="related")
      assert html =~ "Activity"
      refute html =~ "-mb-px"
    end

    test "renders related content as an overview section" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          include_related: true
        })

      assert html =~ "Related content"
      refute html =~ ~s(phx-value-tab="related")
    end

    test "normalizes removed related tab to overview" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          active_tab: "related",
          include_related: true
        })

      assert html =~ "Test overview content"
      assert html =~ "Related content"
      refute html =~ ~s(phx-value-tab="related")
    end

    test "normalizes legacy versions tab to activity" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          active_tab: "versions",
          include_activity: true
        })

      assert html =~ "Activity content"
      refute html =~ "Versions content"
    end

    test "renders overview content by default" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          active_tab: "overview"
        })

      assert html =~ "Test overview content"
    end

    test "renders right rail when enabled" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          show_right_rail: true
        })

      assert html =~ "Right rail core content"
    end

    test "stacks detail layout on mobile and restores side rail on large screens" do
      html = render_record_page(%{display_id: "INV-1001", show_right_rail: true})

      assert html =~ "min-h-full"
      assert html =~ "lg:flex-row"
      assert html =~ "lg:overflow-hidden"
      assert html =~ "overflow-visible"
      assert html =~ "record-page-tab-switcher-invoice"
      assert html =~ "appearance-none"
      assert html =~ "min-w-max"
      assert html =~ "overflow-y-hidden"
      assert html =~ "lg:w-80"
      assert html =~ "pb-8"
    end

    test "hides right rail when disabled" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          show_right_rail: false
        })

      refute html =~ "Right rail core content"
    end

    test "renders header subtitle" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          include_subtitle: true
        })

      assert html =~ "Customer: Acme Corp"
    end

    test "renders core actions" do
      html =
        render_record_page(%{
          display_id: "INV-1001",
          include_core_actions: true
        })

      assert html =~ "Edit Invoice"
    end
  end

  describe "status_badge colors" do
    test "renders success colors for posted status" do
      html = render_record_page(%{display_id: "TEST", status: "posted"})
      assert html =~ "bg-success/20"
    end

    test "renders warning colors for pending status" do
      html = render_record_page(%{display_id: "TEST", status: "pending"})
      assert html =~ "bg-warning/20"
    end

    test "renders error colors for void status" do
      html = render_record_page(%{display_id: "TEST", status: "void"})
      assert html =~ "bg-error/20"
    end

    test "handles atom statuses without crashing" do
      html = render_record_page(%{display_id: "TEST", status: :approved})
      assert html =~ "bg-success/20"
      assert html =~ "Approved"
    end

    test "renders pending_approval atom with correct color and label" do
      html = render_record_page(%{display_id: "TEST", status: :pending_approval})
      assert html =~ "bg-warning/20"
      assert html =~ "Pending approval"
    end

    test "renders rejected atom with error color" do
      html = render_record_page(%{display_id: "TEST", status: :rejected})
      assert html =~ "bg-error/20"
    end

    test "renders payment_status atoms" do
      html = render_record_page(%{display_id: "TEST", status: :unpaid})
      assert html =~ "bg-warning/20"
      assert html =~ "Unpaid"

      html = render_record_page(%{display_id: "TEST", status: :partially_paid})
      assert html =~ "bg-info/20"
      assert html =~ "Partially paid"

      html = render_record_page(%{display_id: "TEST", status: :paid})
      assert html =~ "bg-success/20"
    end
  end

  describe "source_badge formatting" do
    test "formats stripe source" do
      html = render_record_page(%{display_id: "TEST", source: "stripe"})
      assert html =~ "Stripe"
    end

    test "formats qbo source" do
      html = render_record_page(%{display_id: "TEST", source: "qbo"})
      assert html =~ "QuickBooks"
    end

    test "formats csv source" do
      html = render_record_page(%{display_id: "TEST", source: "csv"})
      assert html =~ "CSV"
    end
  end

  describe "back_link/1" do
    test "renders link with label" do
      html =
        render_component(&RecordPage.back_link/1,
          to: "/invoices",
          label: "Back to Invoices"
        )

      assert html =~ "Back to Invoices"
      assert html =~ ~s(href="/invoices")
    end

    test "uses default label" do
      html =
        render_component(&RecordPage.back_link/1,
          to: "/invoices"
        )

      assert html =~ "Back"
    end
  end

  describe "action_button/1" do
    test "renders primary variant" do
      html =
        render_component(&RecordPage.action_button/1,
          label: "Post",
          variant: :primary
        )

      assert html =~ "Post"
      assert html =~ "bg-primary"
    end

    test "renders secondary variant" do
      html =
        render_component(&RecordPage.action_button/1,
          label: "Edit",
          variant: :secondary
        )

      assert html =~ "Edit"
      assert html =~ "border-neutral"
    end

    test "renders danger variant" do
      html =
        render_component(&RecordPage.action_button/1,
          label: "Delete",
          variant: :danger
        )

      assert html =~ "Delete"
      assert html =~ "bg-error"
    end

    test "renders with icon" do
      html =
        render_component(&RecordPage.action_button/1,
          label: "Refresh",
          icon: "hero-arrow-path"
        )

      assert html =~ "Refresh"
      assert html =~ "hero-arrow-path"
    end
  end

  # ============================================================================
  # Test Helpers
  # ============================================================================

  defp render_record_page(opts) do
    tenant = %{id: "tenant-123", name: "Test Tenant"}
    record = %{id: "rec-456", display_name: "Test Record"}

    assigns = %{
      tenant: tenant,
      record: record,
      resource_type: :invoice,
      display_id: opts[:display_id] || "TEST-001",
      status: opts[:status],
      source: opts[:source],
      active_tab: opts[:active_tab] || "overview",
      show_right_rail: Map.get(opts, :show_right_rail, true)
    }

    # Build slots based on options
    overview_content = [%{inner_block: fn _, _ -> "Test overview content" end}]

    ledger_content =
      if opts[:include_ledger],
        do: [%{inner_block: fn _, _ -> "Ledger content" end}],
        else: []

    related_content =
      if opts[:include_related],
        do: [%{inner_block: fn _, _ -> "Related content" end}],
        else: []

    activity_content =
      if opts[:include_activity],
        do: [%{inner_block: fn _, _ -> "Activity content" end}],
        else: []

    right_rail_core = [%{inner_block: fn _, _ -> "Right rail core content" end}]

    header_subtitle =
      if opts[:include_subtitle],
        do: [%{inner_block: fn _, _ -> "Customer: Acme Corp" end}],
        else: []

    core_actions =
      if opts[:include_core_actions],
        do: [%{inner_block: fn _, _ -> "<button>Edit Invoice</button>" end}],
        else: []

    assigns =
      assigns
      |> Map.put(:overview_content, overview_content)
      |> Map.put(:ledger_content, ledger_content)
      |> Map.put(:related_content, related_content)
      |> Map.put(:activity_content, activity_content)
      |> Map.put(:right_rail_core, right_rail_core)
      |> Map.put(:header_subtitle, header_subtitle)
      |> Map.put(:core_actions, core_actions)
      |> Map.put(:core_tabs, [])

    render_component(&RecordPage.record_page/1, assigns)
  end
end
