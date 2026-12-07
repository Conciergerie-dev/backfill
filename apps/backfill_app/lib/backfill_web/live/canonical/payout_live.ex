# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.PayoutLive do
  @moduledoc """
  LiveView for payout list and detail views.

  Features:
  - Full-width data table with sortable columns
  - Slide-in detail pane with reconciliation data
  - Linked payments for reconciled payouts
  - URL-persisted state for filters, sort, and selection
  """
  use BackfillWeb, :live_view

  alias BackfillWeb.Helpers.ListPage.Events

  alias BackfillWeb.Canonical.PayoutLive.Data
  alias BackfillWeb.Canonical.PayoutLive.Views
  alias BackfillWeb.Helpers.ActivityHelpers
  alias BackfillWeb.Helpers.ListPage.Mount
  alias BackfillWeb.ListConfigs.PayoutListConfig

  @filter_spec [
    search: "q",
    status: "status",
    reconciled: "reconciled",
    date_from: "from",
    date_to: "to"
  ]

  use BackfillWeb.ListPage,
    config_module: PayoutListConfig,
    resource_name: :payouts,
    load_fn: :load_payouts,
    push_url_fn: :push_url_params,
    select_fn: :select_payout,
    clear_fn: :clear_selection,
    selected_record_key: :selected_payout,
    load_detail_fn: {BackfillWeb.Canonical.PayoutLive.Data, :load_payout_detail},
    saved_views: %{
      scope: :payouts,
      base_path: "/payouts",
      filter_keys: %{
        "q" => :search,
        "status" => :status,
        "reconciled" => :reconciled,
        "from" => :date_from,
        "to" => :date_to
      }
    }

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> Mount.init_list_assigns(
        config_module: PayoutListConfig,
        resource_name: :payouts,
        selected_record_key: :selected_payout
      )
      |> assign(:linked_payments, [])
      |> assign(:journal_entries, [])
      |> assign(:activity_timeline, [])
      |> assign(:versions, [])
      |> assign(:grouped_payouts, nil)
      |> assign(:payout_breakdown, nil)
      |> assign(:payout_detail_calculation, nil)

    socket =
      if connected?(socket) do
        load_saved_views(socket)
      else
        socket
      end

    {:ok, socket, layout: false}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    socket = __lp_ensure_list_loaded__(socket, params)

    socket =
      case socket.assigns.live_action do
        :show ->
          payout_id = params["id"]

          socket =
            socket
            |> assign(:selected_id, payout_id)
            |> Data.load_payout_detail(payout_id)

          if socket.assigns.active_tab == "breakdown" && socket.assigns.selected_payout do
            Data.load_payout_breakdown(socket)
          else
            socket
          end

        :index ->
          socket
          |> assign(:selected_id, nil)
          |> assign(:selected_payout, nil)
          |> assign(:payout_detail_calculation, nil)
      end

    {:noreply, socket}
  end

  @impl true
  def render(assigns), do: Views.payout_page(assigns)

  # ============================================================================
  # Macro-Required Private Functions
  # ============================================================================

  defp load_payouts(socket), do: Data.load_payouts(socket)

  # ============================================================================
  # Event Handlers
  # ============================================================================

  @impl true
  def handle_event("change_tab", %{"tab" => "breakdown"}, socket) do
    socket = assign(socket, :active_tab, "breakdown")

    socket =
      if socket.assigns.payout_breakdown == nil && socket.assigns.selected_payout != nil do
        Data.load_payout_breakdown(socket)
      else
        socket
      end

    {:noreply, socket}
  end

  @impl true
  def handle_event("change_tab", %{"tab" => tab}, socket) when tab in ["activity", "versions"],
    do: ActivityHelpers.open_activity(socket, "payout", socket.assigns.selected_payout.id)

  @impl true
  def handle_event("filter_change", params, socket),
    do: Events.apply_filters(socket, params, @filter_spec, &push_url_params/1)

  @impl true
  def handle_event("clear_filters", _params, socket),
    do: Events.reset_filters(socket, @filter_spec, &push_url_params/1)

  @impl true
  def handle_event("close_detail", _params, socket),
    do: {:noreply, clear_selection(socket)}
end
