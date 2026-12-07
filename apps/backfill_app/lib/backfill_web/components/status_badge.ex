# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.StatusBadge do
  @moduledoc """
  Shared status badge component for displaying record statuses.

  Provides a consistent look for status indicators across all canonical
  LiveViews (invoices, payments, expenses, etc.).

  ## Usage

      <StatusBadge.status_badge status={@record.status} />

  Or import in your LiveView:

      import BackfillWeb.Components.StatusBadge
  """

  use Phoenix.Component

  @status_colors %{
    # Success states
    "paid" => {"bg-success/20", "text-success"},
    "succeeded" => {"bg-success/20", "text-success"},
    "posted" => {"bg-success/20", "text-success"},
    "approved" => {"bg-success/20", "text-success"},
    # Warning/pending states
    "pending" => {"bg-warning/20", "text-warning"},
    "pending_approval" => {"bg-warning/20", "text-warning"},
    "unpaid" => {"bg-warning/20", "text-warning"},
    "open" => {"bg-info/20", "text-info"},
    "partially_paid" => {"bg-info/20", "text-info"},
    # Error states
    "failed" => {"bg-error/20", "text-error"},
    "rejected" => {"bg-error/20", "text-error"},
    "uncollectible" => {"bg-error/20", "text-error"},
    "void" => {"bg-base-300", "text-base-content/50"},
    # Info states
    "refunded" => {"bg-info/20", "text-info"},
    # Neutral states
    "draft" => {"bg-base-300", "text-base-content/70"}
  }

  @default_colors {"bg-base-300", "text-base-content/70"}

  @doc """
  Renders a status badge pill.

  ## Attributes

  - `status` - The status value (string or atom)
  - `colors` - Optional override map of `%{"status" => {"bg_class", "text_class"}}`.
    Merged on top of defaults, so you only need to specify overrides.
  - `class` - Additional CSS classes (optional)
  """
  attr(:status, :any, required: true)
  attr(:colors, :map, default: %{})
  attr(:class, :string, default: nil)

  def status_badge(assigns) do
    status_str = to_string(assigns.status || "unknown")
    colors = Map.merge(@status_colors, assigns.colors)
    {bg, text} = Map.get(colors, status_str, @default_colors)

    assigns =
      assigns
      |> assign(:bg, bg)
      |> assign(:text, text)
      |> assign(:label, status_str |> String.replace("_", " ") |> String.capitalize())

    ~H"""
    <span class={["px-2 py-0.5 text-xs font-medium rounded-full", @bg, @text, @class]}>
      {@label}
    </span>
    """
  end
end
