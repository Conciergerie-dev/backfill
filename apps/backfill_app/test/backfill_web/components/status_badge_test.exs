# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.StatusBadgeTest do
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest
  import Phoenix.Component, only: [sigil_H: 2]

  alias BackfillWeb.Components.StatusBadge

  defp render_badge(status, opts \\ []) do
    assigns = %{
      status: status,
      colors: Keyword.get(opts, :colors, %{}),
      class: Keyword.get(opts, :class)
    }

    rendered_to_string(~H"""
    <StatusBadge.status_badge status={@status} colors={@colors} class={@class} />
    """)
  end

  describe "string statuses" do
    test "renders success color for paid" do
      html = render_badge("paid")
      assert html =~ "bg-success/20"
      assert html =~ "text-success"
      assert html =~ "Paid"
    end

    test "renders success color for posted" do
      html = render_badge("posted")
      assert html =~ "bg-success/20"
      assert html =~ "Posted"
    end

    test "renders success color for approved" do
      html = render_badge("approved")
      assert html =~ "bg-success/20"
      assert html =~ "Approved"
    end

    test "renders warning color for pending" do
      html = render_badge("pending")
      assert html =~ "bg-warning/20"
      assert html =~ "Pending"
    end

    test "renders warning color for pending_approval" do
      html = render_badge("pending_approval")
      assert html =~ "bg-warning/20"
      assert html =~ "Pending approval"
    end

    test "renders info color for open" do
      html = render_badge("open")
      assert html =~ "bg-info/20"
      assert html =~ "Open"
    end

    test "renders error color for rejected" do
      html = render_badge("rejected")
      assert html =~ "bg-error/20"
      assert html =~ "Rejected"
    end

    test "renders neutral color for draft" do
      html = render_badge("draft")
      assert html =~ "bg-base-300"
      assert html =~ "Draft"
    end

    test "renders default color for unknown status" do
      html = render_badge("something_weird")
      assert html =~ "bg-base-300"
      assert html =~ "Something weird"
    end
  end

  describe "atom statuses" do
    test "renders success color for :approved" do
      html = render_badge(:approved)
      assert html =~ "bg-success/20"
      assert html =~ "Approved"
    end

    test "renders success color for :paid" do
      html = render_badge(:paid)
      assert html =~ "bg-success/20"
      assert html =~ "Paid"
    end

    test "renders warning color for :pending_approval" do
      html = render_badge(:pending_approval)
      assert html =~ "bg-warning/20"
      assert html =~ "Pending approval"
    end

    test "renders warning color for :unpaid" do
      html = render_badge(:unpaid)
      assert html =~ "bg-warning/20"
      assert html =~ "Unpaid"
    end

    test "renders info color for :partially_paid" do
      html = render_badge(:partially_paid)
      assert html =~ "bg-info/20"
      assert html =~ "Partially paid"
    end

    test "renders error color for :rejected" do
      html = render_badge(:rejected)
      assert html =~ "bg-error/20"
      assert html =~ "Rejected"
    end

    test "renders error color for :uncollectible" do
      html = render_badge(:uncollectible)
      assert html =~ "bg-error/20"
      assert html =~ "Uncollectible"
    end

    test "renders neutral color for :draft" do
      html = render_badge(:draft)
      assert html =~ "bg-base-300"
      assert html =~ "Draft"
    end

    test "renders error color for :void" do
      html = render_badge(:void)
      assert html =~ "bg-base-300"
      assert html =~ "text-base-content/50"
      assert html =~ "Void"
    end
  end

  describe "nil handling" do
    test "renders 'Unknown' for nil status" do
      html = render_badge(nil)
      assert html =~ "Unknown"
    end
  end

  describe "label formatting" do
    test "replaces underscores with spaces" do
      html = render_badge("pending_approval")
      assert html =~ "Pending approval"
    end

    test "capitalizes first letter" do
      html = render_badge(:draft)
      assert html =~ "Draft"
    end

    test "handles multi-underscore atoms" do
      html = render_badge(:partially_paid)
      assert html =~ "Partially paid"
    end
  end

  describe "custom colors" do
    test "overrides default color for a status" do
      html = render_badge("draft", colors: %{"draft" => {"bg-primary/20", "text-primary"}})
      assert html =~ "bg-primary/20"
      assert html =~ "text-primary"
    end

    test "preserves defaults for non-overridden statuses" do
      html = render_badge("paid", colors: %{"draft" => {"bg-primary/20", "text-primary"}})
      assert html =~ "bg-success/20"
    end
  end

  describe "custom class" do
    test "adds extra CSS class" do
      html = render_badge("paid", class: "ml-2")
      assert html =~ "ml-2"
    end
  end
end
