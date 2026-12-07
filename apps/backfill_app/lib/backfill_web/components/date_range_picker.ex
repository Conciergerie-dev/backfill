# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.DateRangePicker do
  @moduledoc """
  A date range picker LiveComponent.

  Provides a popover with quick presets (All time, This week, This month, etc.),
  from/to display, and a month picker grid showing 2 years side-by-side.

  ## Usage

      <.live_component
        module={DateRangePicker}
        id="date-picker-date_from"
        from_key={:date_from}
        to_key={:date_to}
        from_value={@filters[:date_from]}
        to_value={@filters[:date_to]}
        label="Date"
        filter_event="filter_change"
      />

  ## Events

  When Apply is clicked, sends to parent:

      {:date_range_changed, %{from_key: :date_from, to_key: :date_to, from: "2025-10-01", to: "2026-01-31"}}

  The parent should handle this in `handle_info/2` to update filters.
  """
  use Phoenix.LiveComponent

  import BackfillWeb.CoreComponents, only: [icon: 1]

  @impl true
  def mount(socket) do
    {:ok,
     socket
     |> assign(:is_open, false)
     |> assign(:selection_mode, :from)
     |> assign(:temp_from, nil)
     |> assign(:temp_to, nil)
     |> assign(:display_year, Date.utc_today().year)}
  end

  @impl true
  def update(assigns, socket) do
    # Parse from_value and to_value into Dates
    from_date = parse_date(assigns[:from_value])
    to_date = parse_date(assigns[:to_value])

    socket =
      socket
      |> assign(assigns)
      |> assign_new(:temp_from, fn -> from_date end)
      |> assign_new(:temp_to, fn -> to_date end)

    # If popover is closed, sync temp values with actual values
    socket =
      if not socket.assigns.is_open do
        socket
        |> assign(:temp_from, from_date)
        |> assign(:temp_to, to_date)
        |> assign(:selection_mode, :from)
      else
        socket
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="relative" phx-click-away="close" phx-target={@myself}>
      <label class="block text-xs font-medium text-base-content/60 mb-1">
        {@label}
      </label>

      <button
        type="button"
        phx-click="toggle"
        phx-target={@myself}
        class={[
          "flex items-center gap-2 px-3 py-[10px] text-sm border rounded-lg bg-base-100 min-w-[200px] justify-between",
          "border-neutral hover:border-primary/50 focus:outline-none focus:ring-2 focus:ring-primary",
          @is_open && "ring-2 ring-primary"
        ]}
      >
        <div class="flex items-center gap-2">
          <.icon name="hero-calendar" class="size-4 text-base-content/60" />
          <span class="text-base-content">{format_display(@from_value, @to_value)}</span>
        </div>
        <.icon name="hero-chevron-down" class={"size-3 text-base-content/60 #{if @is_open, do: "rotate-180", else: ""}"} />
      </button>

      <div
        :if={@is_open}
        class="absolute z-50 mt-2 p-3 sm:p-4 bg-base-100 border border-neutral rounded-lg shadow-xl w-[calc(100vw-2rem)] max-w-[500px] sm:w-[500px] left-0"
      >
        <form phx-change="form_change" phx-target={@myself} phx-submit="apply">
          <select
            phx-change="select_preset"
            phx-target={@myself}
            class="select select-sm select-bordered w-full mb-4"
            name="preset"
          >
            <option value="">Show transactions for...</option>
            <option value="all_time">All time</option>
            <option value="this_week">This week</option>
            <option value="this_month">This month</option>
            <option value="this_year">This year</option>
            <option value="last_week">Last week</option>
            <option value="last_month">Last month</option>
            <option value="last_year">Last year</option>
            <option value={"year_#{Date.utc_today().year - 2}"}>{Date.utc_today().year - 2}</option>
            <option value={"year_#{Date.utc_today().year - 3}"}>{Date.utc_today().year - 3}</option>
          </select>

          <div class="flex justify-center items-center gap-3 mb-4 text-sm">
            <input
              type="date"
              name="temp_from"
              value={@temp_from && Date.to_iso8601(@temp_from)}
              phx-change="date_input_change"
              phx-target={@myself}
              placeholder="Start date"
              class={[
                "px-2 py-1 rounded bg-transparent border border-transparent cursor-pointer",
                "hover:border-neutral focus:border-primary focus:outline-none focus:ring-1 focus:ring-primary",
                @selection_mode == :from && "bg-primary/10 text-primary font-medium"
              ]}
            />
            <span class="text-base-content/40">—</span>
            <input
              type="date"
              name="temp_to"
              value={@temp_to && Date.to_iso8601(@temp_to)}
              phx-change="date_input_change"
              phx-target={@myself}
              placeholder="End date"
              class={[
                "px-2 py-1 rounded bg-transparent border border-transparent cursor-pointer",
                "hover:border-neutral focus:border-primary focus:outline-none focus:ring-1 focus:ring-primary",
                @selection_mode == :to && "bg-primary/10 text-primary font-medium"
              ]}
            />
          </div>
        </form>

        <div class="flex items-center justify-between mb-3">
          <button
            type="button"
            phx-click="prev_year"
            phx-target={@myself}
            class="btn btn-ghost btn-xs"
          >
            <.icon name="hero-chevron-left" class="size-4" />
          </button>
          <span class="text-sm font-medium text-base-content">
            {@display_year - 1} — {@display_year}
          </span>
          <button
            type="button"
            phx-click="next_year"
            phx-target={@myself}
            class="btn btn-ghost btn-xs"
          >
            <.icon name="hero-chevron-right" class="size-4" />
          </button>
        </div>

        <div class="flex flex-col gap-4 sm:flex-row sm:gap-6">
          <.year_grid
            year={@display_year - 1}
            temp_from={@temp_from}
            temp_to={@temp_to}
            myself={@myself}
          />
          <.year_grid
            year={@display_year}
            temp_from={@temp_from}
            temp_to={@temp_to}
            myself={@myself}
          />
        </div>

        <div class="flex justify-end gap-2 mt-4 pt-4 border-t border-neutral">
          <button
            type="button"
            phx-click="clear"
            phx-target={@myself}
            class="btn btn-ghost btn-sm"
          >
            Clear
          </button>
          <button
            type="button"
            phx-click="apply"
            phx-target={@myself}
            class="btn btn-primary btn-sm"
          >
            Apply
          </button>
        </div>
      </div>
    </div>
    """
  end

  attr(:year, :integer, required: true)
  attr(:temp_from, :any, required: true)
  attr(:temp_to, :any, required: true)
  attr(:myself, :any, required: true)

  defp year_grid(assigns) do
    months = [
      {"Jan", 1},
      {"Feb", 2},
      {"Mar", 3},
      {"Apr", 4},
      {"May", 5},
      {"Jun", 6},
      {"Jul", 7},
      {"Aug", 8},
      {"Sep", 9},
      {"Oct", 10},
      {"Nov", 11},
      {"Dec", 12}
    ]

    assigns = assign(assigns, :months, months)

    ~H"""
    <div class="flex-1">
      <div class="text-xs font-medium text-base-content/60 text-center mb-2">{@year}</div>
      <div class="grid grid-cols-4 gap-1">
        <%= for {label, month} <- @months do %>
          <% month_date = Date.new!(@year, month, 1) %>
          <button
            type="button"
            phx-click="select_month"
            phx-value-year={@year}
            phx-value-month={month}
            phx-target={@myself}
            class={[
              "px-2 py-1.5 text-xs rounded transition-colors",
              month_class(month_date, @temp_from, @temp_to)
            ]}
          >
            {label}
          </button>
        <% end %>
      </div>
    </div>
    """
  end

  defp month_class(month_date, temp_from, temp_to) do
    cond do
      is_start_month?(month_date, temp_from) ->
        "bg-primary text-primary-content font-medium"

      is_end_month?(month_date, temp_to) ->
        "bg-primary text-primary-content font-medium"

      is_in_range?(month_date, temp_from, temp_to) ->
        "bg-primary/20 text-primary"

      true ->
        "hover:bg-base-200 text-base-content"
    end
  end

  defp is_start_month?(_month_date, nil), do: false

  defp is_start_month?(month_date, from_date) do
    month_date.year == from_date.year and month_date.month == from_date.month
  end

  defp is_end_month?(_month_date, nil), do: false

  defp is_end_month?(month_date, to_date) do
    month_date.year == to_date.year and month_date.month == to_date.month
  end

  defp is_in_range?(_month_date, nil, _), do: false
  defp is_in_range?(_month_date, _, nil), do: false

  defp is_in_range?(month_date, from_date, to_date) do
    month_start = Date.new!(month_date.year, month_date.month, 1)

    Date.compare(month_start, from_date) in [:gt, :eq] and
      Date.compare(month_start, to_date) in [:lt, :eq]
  end

  # ============================================================================
  # Event Handlers
  # ============================================================================

  @impl true
  def handle_event("toggle", _params, socket) do
    {:noreply, assign(socket, :is_open, not socket.assigns.is_open)}
  end

  @impl true
  def handle_event("form_change", _params, socket) do
    # No-op: individual inputs handle their own changes
    {:noreply, socket}
  end

  @impl true
  def handle_event("date_input_change", %{"temp_from" => value}, socket) do
    date = parse_date(value)

    {:noreply,
     socket
     |> assign(:temp_from, date)
     |> assign(:selection_mode, :to)}
  end

  def handle_event("date_input_change", %{"temp_to" => value}, socket) do
    date = parse_date(value)

    {:noreply,
     socket
     |> assign(:temp_to, date)
     |> assign(:selection_mode, :from)}
  end

  @impl true
  def handle_event("close", _params, socket) do
    # Reset temp values to actual values on close
    from_date = parse_date(socket.assigns[:from_value])
    to_date = parse_date(socket.assigns[:to_value])

    {:noreply,
     socket
     |> assign(:is_open, false)
     |> assign(:temp_from, from_date)
     |> assign(:temp_to, to_date)
     |> assign(:selection_mode, :from)}
  end

  @impl true
  def handle_event("prev_year", _params, socket) do
    {:noreply, assign(socket, :display_year, socket.assigns.display_year - 1)}
  end

  @impl true
  def handle_event("next_year", _params, socket) do
    {:noreply, assign(socket, :display_year, socket.assigns.display_year + 1)}
  end

  @impl true
  def handle_event("select_month", %{"year" => year_str, "month" => month_str}, socket) do
    year = String.to_integer(year_str)
    month = String.to_integer(month_str)

    socket =
      case socket.assigns.selection_mode do
        :from ->
          from_date = first_of_month(year, month)

          socket
          |> assign(:temp_from, from_date)
          |> assign(:temp_to, nil)
          |> assign(:selection_mode, :to)

        :to ->
          to_date = last_of_month(year, month)
          temp_from = socket.assigns.temp_from

          # Auto-swap if to is before from
          {from_date, to_date} =
            if temp_from && Date.compare(to_date, temp_from) == :lt do
              {first_of_month(year, month), last_of_month(temp_from.year, temp_from.month)}
            else
              {temp_from, to_date}
            end

          socket
          |> assign(:temp_from, from_date)
          |> assign(:temp_to, to_date)
          |> assign(:selection_mode, :from)
      end

    {:noreply, socket}
  end

  @impl true
  def handle_event("select_preset", %{"preset" => ""}, socket) do
    # Empty preset (placeholder) - do nothing
    {:noreply, socket}
  end

  def handle_event("select_preset", %{"preset" => preset}, socket) do
    {from_date, to_date} = preset_dates(preset)

    # Auto-apply and close
    from_key = socket.assigns.from_key
    to_key = socket.assigns.to_key
    filter_event = socket.assigns[:filter_event] || "filter_change"

    from_str = if from_date, do: Date.to_iso8601(from_date), else: ""
    to_str = if to_date, do: Date.to_iso8601(to_date), else: ""

    send(self(), {filter_event, %{to_string(from_key) => from_str, to_string(to_key) => to_str}})

    {:noreply,
     socket
     |> assign(:temp_from, from_date)
     |> assign(:temp_to, to_date)
     |> assign(:selection_mode, :from)
     |> assign(:is_open, false)}
  end

  @impl true
  def handle_event("clear", _params, socket) do
    # Apply cleared values immediately
    from_key = socket.assigns.from_key
    to_key = socket.assigns.to_key
    filter_event = socket.assigns[:filter_event] || "filter_change"

    send(self(), {filter_event, %{to_string(from_key) => "", to_string(to_key) => ""}})

    {:noreply,
     socket
     |> assign(:is_open, false)
     |> assign(:temp_from, nil)
     |> assign(:temp_to, nil)
     |> assign(:selection_mode, :from)}
  end

  @impl true
  def handle_event("apply", _params, socket) do
    from_key = socket.assigns.from_key
    to_key = socket.assigns.to_key
    temp_from = socket.assigns.temp_from
    temp_to = socket.assigns.temp_to
    filter_event = socket.assigns[:filter_event] || "filter_change"

    from_str = if temp_from, do: Date.to_iso8601(temp_from), else: ""
    to_str = if temp_to, do: Date.to_iso8601(temp_to), else: ""

    send(self(), {filter_event, %{to_string(from_key) => from_str, to_string(to_key) => to_str}})

    {:noreply, assign(socket, :is_open, false)}
  end

  # ============================================================================
  # Helpers
  # ============================================================================

  defp parse_date(nil), do: nil
  defp parse_date(""), do: nil
  defp parse_date(%Date{} = date), do: date

  defp parse_date(date_string) when is_binary(date_string) do
    case Date.from_iso8601(date_string) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_), do: nil

  defp format_display(nil, nil), do: "All time"
  defp format_display("", ""), do: "All time"
  defp format_display("", nil), do: "All time"
  defp format_display(nil, ""), do: "All time"

  defp format_display(from, to) do
    from_date = parse_date(from)
    to_date = parse_date(to)

    case {from_date, to_date} do
      {nil, nil} -> "All time"
      {from_d, nil} -> "#{format_date(from_d)} — ..."
      {nil, to_d} -> "... — #{format_date(to_d)}"
      {from_d, to_d} -> "#{format_date(from_d)} — #{format_date(to_d)}"
    end
  end

  defp format_date(nil), do: nil

  defp format_date(%Date{} = date) do
    month_name =
      case date.month do
        1 -> "Jan"
        2 -> "Feb"
        3 -> "Mar"
        4 -> "Apr"
        5 -> "May"
        6 -> "Jun"
        7 -> "Jul"
        8 -> "Aug"
        9 -> "Sep"
        10 -> "Oct"
        11 -> "Nov"
        12 -> "Dec"
      end

    "#{month_name} #{date.day}, #{date.year}"
  end

  defp first_of_month(year, month), do: Date.new!(year, month, 1)

  defp last_of_month(year, month) do
    Date.end_of_month(Date.new!(year, month, 1))
  end

  defp today, do: Date.utc_today()

  defp preset_dates(""), do: {nil, nil}
  defp preset_dates("all_time"), do: {nil, nil}

  defp preset_dates("this_week") do
    {Date.beginning_of_week(today()), today()}
  end

  defp preset_dates("this_month") do
    {Date.beginning_of_month(today()), today()}
  end

  defp preset_dates("this_year") do
    {Date.new!(today().year, 1, 1), today()}
  end

  defp preset_dates("last_week") do
    last = Date.add(today(), -7)
    {Date.beginning_of_week(last), Date.end_of_week(last)}
  end

  defp preset_dates("last_month") do
    last = Date.add(Date.beginning_of_month(today()), -1)
    {Date.beginning_of_month(last), Date.end_of_month(last)}
  end

  defp preset_dates("last_year") do
    y = today().year - 1
    {Date.new!(y, 1, 1), Date.new!(y, 12, 31)}
  end

  defp preset_dates("year_" <> year_str) do
    case Integer.parse(year_str) do
      {year, ""} -> {Date.new!(year, 1, 1), Date.new!(year, 12, 31)}
      _ -> {nil, nil}
    end
  end

  defp preset_dates(_), do: {nil, nil}
end
