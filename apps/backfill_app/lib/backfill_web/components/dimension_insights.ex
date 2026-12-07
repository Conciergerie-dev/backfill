# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.DimensionInsights do
  @moduledoc "Dimension usage statistics and validation issues for the selected tenant."
  use BackfillWeb, :html

  attr(:stats, :map, required: true)

  def panel(assigns) do
    ~H"""
    <div class="bg-base-100 border border-info/30 rounded-lg overflow-hidden" id="validation-insights-panel">
      <div class="px-6 py-4 border-b border-info/20 bg-info/5">
        <h2 class="text-base font-semibold text-base-content flex items-center gap-2">
          <.icon name="hero-chart-bar" class="size-5 text-info" />
          Validation Insights
        </h2>
        <p class="text-xs text-base-content/60 mt-1">
          Overview of dimension usage and validation status
        </p>
      </div>

      <div class="p-6">
        <div class="grid grid-cols-1 md:grid-cols-4 gap-4 mb-6">
          <.stat_card
            label="Active Dimensions"
            value={@stats.definitions.active}
            sublabel={"#{@stats.definitions.inactive} inactive"}
            icon="hero-adjustments-horizontal"
            color="success"
          />
          <.stat_card
            label="Required Scopes"
            value={@stats.definitions.with_required_scopes}
            sublabel="dimensions with required scopes"
            icon="hero-shield-check"
            color="warning"
          />
          <.stat_card
            label="Open Issues"
            value={@stats.quarantine.open_dimension_issues}
            sublabel="dimension-related quarantine records"
            icon="hero-exclamation-triangle"
            color={if @stats.quarantine.open_dimension_issues > 0, do: "error", else: "success"}
          />
          <.stat_card
            label="Total Definitions"
            value={@stats.definitions.total}
            sublabel="dimension keys defined"
            icon="hero-tag"
            color="info"
          />
        </div>

        <%= if @stats.recent_issues != [] do %>
          <div class="border border-neutral rounded-lg overflow-hidden">
            <div class="px-4 py-3 bg-base-200 border-b border-neutral">
              <h3 class="text-sm font-medium text-base-content">Recent Dimension Issues</h3>
            </div>
            <div class="divide-y divide-neutral">
              <%= for issue <- @stats.recent_issues do %>
                <div class="px-4 py-3 flex items-center justify-between">
                  <div>
                    <p class="text-sm text-base-content">{issue.reason}</p>
                    <p class="text-xs text-base-content/60 mt-0.5">
                      {issue.workflow} &middot; {format_relative_time(issue.inserted_at)}
                    </p>
                  </div>
                  <span class={[
                    "inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium",
                    issue_status_class(issue.status)
                  ]}>
                    {issue.status}
                  </span>
                </div>
              <% end %>
            </div>
            <div class="px-4 py-3 bg-base-200 border-t border-neutral">
              <.link
                navigate={~p"/inbox?type=errors"}
                class="text-sm text-primary hover:underline"
              >
                View all error records &rarr;
              </.link>
            </div>
          </div>
        <% else %>
          <div class="text-center py-8 text-base-content/60">
            <.icon name="hero-check-circle" class="size-12 mx-auto text-success/50 mb-2" />
            <p class="text-sm">No dimension validation issues found</p>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp stat_card(assigns) do
    ~H"""
    <div class="bg-base-200/50 rounded-lg p-4">
      <div class="flex items-center gap-3">
        <div class={["p-2 rounded-lg", stat_icon_bg(@color)]}>
          <.icon name={@icon} class={"size-5 #{stat_icon_color(@color)}"} />
        </div>
        <div>
          <p class="text-2xl font-semibold text-base-content">{@value}</p>
          <p class="text-xs text-base-content/60">{@label}</p>
        </div>
      </div>
      <p class="text-xs text-base-content/50 mt-2">{@sublabel}</p>
    </div>
    """
  end

  defp stat_icon_bg("success"), do: "bg-success/15"
  defp stat_icon_bg("warning"), do: "bg-warning/15"
  defp stat_icon_bg("error"), do: "bg-error/15"
  defp stat_icon_bg("info"), do: "bg-info/15"
  defp stat_icon_bg(_), do: "bg-base-300"

  defp stat_icon_color("success"), do: "text-success"
  defp stat_icon_color("warning"), do: "text-warning"
  defp stat_icon_color("error"), do: "text-error"
  defp stat_icon_color("info"), do: "text-info"
  defp stat_icon_color(_), do: "text-base-content"

  defp issue_status_class("open"), do: "bg-warning/15 text-warning"
  defp issue_status_class("investigating"), do: "bg-info/15 text-info"
  defp issue_status_class("resolved"), do: "bg-success/15 text-success"
  defp issue_status_class("failed"), do: "bg-error/15 text-error"
  defp issue_status_class(_), do: "bg-base-300 text-base-content/60"

  defp format_relative_time(nil), do: "unknown"

  defp format_relative_time(datetime) do
    now = DateTime.utc_now()
    diff = DateTime.diff(now, datetime, :second)

    cond do
      diff < 60 -> "just now"
      diff < 3600 -> "#{div(diff, 60)} min ago"
      diff < 86_400 -> "#{div(diff, 3600)} hours ago"
      diff < 604_800 -> "#{div(diff, 86_400)} days ago"
      true -> Calendar.strftime(datetime, "%b %d, %Y")
    end
  end
end
