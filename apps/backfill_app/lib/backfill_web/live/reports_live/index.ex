# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.Index do
  @moduledoc """
  Reports index — redirects to the Profit & Loss report by default.
  """
  use BackfillWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:current_page, :financial_reports)
     |> assign(:page_title, "Financial Reports")}
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    {:noreply, push_navigate(socket, to: ~p"/reports/profit-and-loss", replace: true)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div></div>
    """
  end
end
