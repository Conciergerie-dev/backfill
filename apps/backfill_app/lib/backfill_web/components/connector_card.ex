# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.ConnectorCard do
  @moduledoc """
  Reusable connector card component for displaying connectors.
  """
  use BackfillWeb, :html

  alias BackfillWeb.Components.Badge

  @doc """
  Renders a connector card.

  ## Examples

      <.connector_card connector={@connector} />
  """
  attr(:connector, :map, required: true)
  attr(:class, :string, default: nil)
  attr(:tenant, :map, default: nil)

  def connector_card(assigns) do
    assigns = assign(assigns, :href, detail_path(assigns.connector))

    ~H"""
    <div class={[
      "group relative bg-base-100 rounded-xl border border-neutral/50 hover:border-neutral transition-all duration-200 hover:shadow-md",
      @class
    ]}>
      <.link
        navigate={@href}
        class="block p-6 space-y-4"
      >
        <!-- Header -->
        <div class="flex items-start justify-between gap-4">
          <div class="flex-1 min-w-0">
            <h3 class="text-lg font-semibold text-base-content group-hover:text-primary transition-colors">
              {@connector.name}
            </h3>
            <p class="mt-1 text-sm text-base-content/70 line-clamp-2">
              {@connector.description}
            </p>
          </div>

    <!-- Status Badge -->
          <.status_badge status={@connector.status} />
        </div>

    <!-- Capabilities -->
        <div class="flex flex-wrap gap-2">
          <.capability_badge
            :for={capability <- @connector.capabilities}
            capability={capability}
          />
        </div>

    <!-- Footer Info -->
        <div class="flex items-center justify-between pt-4 border-t border-neutral/50">
          <div class="flex items-center gap-2 text-xs text-base-content/50">
            <.icon name="hero-clock" class="size-4" />
            <span>{@connector.setup_time}</span>
          </div>

          <div class="flex items-center gap-2 text-xs text-base-content/50">
            <.icon name="hero-key" class="size-4" />
            <span>{@connector.auth_type}</span>
          </div>
        </div>

      </.link>
    </div>
    """
  end

  attr(:status, :atom, required: true)

  defp status_badge(assigns) do
    ~H"""
    <Badge.badge variant={status_variant(@status)}>
      {status_label(@status)}
    </Badge.badge>
    """
  end

  defp status_variant(:available), do: "success"
  defp status_variant(:beta), do: "warning"
  defp status_variant(:coming_soon), do: "info"

  defp status_label(:available), do: "Available"
  defp status_label(:beta), do: "Beta"
  defp status_label(:coming_soon), do: "Coming Soon"

  attr(:capability, :atom, required: true)

  defp capability_badge(assigns) do
    ~H"""
    <span class={[
      "inline-flex items-center gap-1 px-2 py-1 text-xs font-medium rounded",
      capability_classes(@capability)
    ]}>
      <.icon name={capability_icon(@capability)} class="size-3" />
      <span>{capability_label(@capability)}</span>
    </span>
    """
  end

  defp capability_classes(:inbound), do: "bg-info/20 text-info"
  defp capability_classes(:outbound), do: "bg-secondary/20 text-secondary"
  defp capability_classes(:webhooks), do: "bg-success/20 text-success"
  defp capability_classes(:oauth), do: "bg-warning/20 text-warning"
  defp capability_classes(:api_key), do: "bg-base-300 text-base-content/70"

  defp capability_icon(:inbound), do: "hero-arrow-down-tray"
  defp capability_icon(:outbound), do: "hero-arrow-up-tray"
  defp capability_icon(:webhooks), do: "hero-bolt"
  defp capability_icon(:oauth), do: "hero-shield-check"
  defp capability_icon(:api_key), do: "hero-key"

  defp capability_label(:inbound), do: "Inbound"
  defp capability_label(:outbound), do: "Outbound"
  defp capability_label(:webhooks), do: "Webhooks"
  defp capability_label(:oauth), do: "OAuth"
  defp capability_label(:api_key), do: "API Key"

  defp detail_path(%{key: key}), do: ~p"/connectors/configure/#{key}"
end
