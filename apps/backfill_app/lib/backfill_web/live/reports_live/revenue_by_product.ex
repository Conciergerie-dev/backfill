# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.RevenueByProduct do
  @moduledoc """
  Revenue by Product report page.

  Groups invoice line items by product dimension showing total revenue,
  quantity sold, average unit price, and percentage of total per product.
  """
  use BackfillWeb, :live_view

  alias Backfill.Cldr.Number, as: CldrNumber
  alias Backfill.Ledger.Reports.Export, as: ReportExport
  alias Backfill.Ledger.Reports.ReportPeriod
  alias Backfill.Ledger.Reports.RevenueByProduct, as: RevenueByProductReport
  alias Backfill.Ledger.Reports.UnsupportedCurrencyError
  alias BackfillWeb.Components.DateRangePicker
  alias BackfillWeb.Components.FilterPanel
  alias BackfillWeb.Components.SearchableSelect
  alias BackfillWeb.CsvExportDownloadController, as: ExportDownloads
  alias BackfillWeb.ReportsLive.Components, as: ReportComponents

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.selected_tenant

    socket =
      socket
      |> assign(:tenant, tenant)
      |> assign(:current_page, :financial_reports)
      |> assign(:page_title, "Revenue by Product")
      |> assign(:report_period_preset, :this_month)
      |> assign(:start_date, nil)
      |> assign(:end_date, nil)
      |> assign(:report, nil)
      |> assign(:sort_by, :total_revenue)
      |> assign(:sort_dir, :desc)

    {:ok, socket}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    preset = ReportPeriod.parse_preset(params["preset"])
    sort_by = parse_sort_by(params["sort_by"])
    sort_dir = parse_sort_dir(params["sort_dir"])
    today = Date.utc_today()

    socket =
      socket
      |> assign(:report_period_preset, preset)
      |> assign(:sort_by, sort_by)
      |> assign(:sort_dir, sort_dir)
      |> compute_dates(preset, params, today)
      |> load_report()

    {:noreply, socket}
  end

  defp parse_sort_by("product_name"), do: :product_name
  defp parse_sort_by("line_count"), do: :line_count
  defp parse_sort_by("total_quantity"), do: :total_quantity
  defp parse_sort_by("avg_unit_price"), do: :avg_unit_price
  defp parse_sort_by("pct_of_total"), do: :pct_of_total
  defp parse_sort_by(_), do: :total_revenue

  defp parse_sort_dir("asc"), do: :asc
  defp parse_sort_dir(_), do: :desc

  defp compute_dates(socket, :custom, params, _today) do
    start_date = parse_date_param(params["start"])
    end_date = parse_date_param(params["end"])

    socket
    |> assign(:start_date, start_date)
    |> assign(:end_date, end_date)
  end

  defp compute_dates(socket, preset, _params, today) do
    {start_date, end_date} = ReportPeriod.date_range_for(preset, today)

    socket
    |> assign(:start_date, start_date)
    |> assign(:end_date, end_date)
  end

  defp parse_date_param(nil), do: nil
  defp parse_date_param(""), do: nil

  defp parse_date_param(str) when is_binary(str) do
    case Date.from_iso8601(str) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  # Event Handlers

  @impl true
  def handle_event("preset_change", %{"preset" => preset_str}, socket) do
    params = build_url_params(socket, %{preset: preset_str})
    {:noreply, push_patch(socket, to: ~p"/reports/revenue-by-product?#{params}")}
  end

  @impl true
  def handle_event("date_change", params, socket) do
    url_params =
      build_url_params(socket, %{
        preset: "custom",
        start: params["start_date"],
        end: params["end_date"]
      })

    {:noreply, push_patch(socket, to: ~p"/reports/revenue-by-product?#{url_params}")}
  end

  @impl true
  def handle_event("sort", %{"column" => column}, socket) do
    col = String.to_existing_atom(column)

    new_dir =
      if socket.assigns.sort_by == col and socket.assigns.sort_dir == :asc, do: :desc, else: :asc

    params =
      build_url_params(socket, %{sort_by: Atom.to_string(col), sort_dir: Atom.to_string(new_dir)})

    {:noreply, push_patch(socket, to: ~p"/reports/revenue-by-product?#{params}")}
  end

  @impl true
  def handle_event("export_csv", _, socket) do
    report = socket.assigns.report

    if is_nil(report) do
      {:noreply, put_flash(socket, :error, "No report to export")}
    else
      tenant = socket.assigns.tenant

      {:ok, export_id, file_name} = ReportExport.export_revenue_by_product(tenant, report)
      download_url = ExportDownloads.download_url(tenant.id, export_id, file_name)

      {:noreply,
       socket
       |> push_event("download_url", %{url: download_url})
       |> put_flash(:success, "CSV exported")}
    end
  end

  # LiveComponent callbacks

  @impl true
  def handle_info({"preset_selected", %{id: preset_str}}, socket) do
    params = build_url_params(socket, %{preset: preset_str})
    {:noreply, push_patch(socket, to: ~p"/reports/revenue-by-product?#{params}")}
  end

  @impl true
  def handle_info({"report_date_changed", params}, socket) do
    url_params =
      build_url_params(socket, %{
        preset: "custom",
        start: params["start_date"],
        end: params["end_date"]
      })

    {:noreply, push_patch(socket, to: ~p"/reports/revenue-by-product?#{url_params}")}
  end

  # Data loading

  defp load_report(socket) do
    case {socket.assigns.start_date, socket.assigns.end_date} do
      {%Date{} = start_date, %Date{} = end_date} ->
        report =
          RevenueByProductReport.generate(
            socket.assigns.tenant.id,
            start_date,
            end_date,
            sort_by: socket.assigns.sort_by,
            sort_dir: socket.assigns.sort_dir
          )

        assign(socket, :report, report)

      _ ->
        assign(socket, :report, nil)
    end
  rescue
    error in UnsupportedCurrencyError ->
      socket
      |> assign(:report, nil)
      |> put_flash(:error, Exception.message(error))
  end

  defp build_url_params(socket, overrides) do
    base = %{
      preset:
        Map.get(
          overrides,
          :preset,
          ReportPeriod.preset_to_param(socket.assigns.report_period_preset)
        )
    }

    base =
      if Map.get(
           overrides,
           :preset,
           ReportPeriod.preset_to_param(socket.assigns.report_period_preset)
         ) == "custom" do
        base
        |> maybe_put(
          :start,
          Map.get(overrides, :start, date_to_string(socket.assigns.start_date))
        )
        |> maybe_put(:end, Map.get(overrides, :end, date_to_string(socket.assigns.end_date)))
      else
        base
      end

    sort_by = Map.get(overrides, :sort_by, Atom.to_string(socket.assigns.sort_by))
    sort_dir = Map.get(overrides, :sort_dir, Atom.to_string(socket.assigns.sort_dir))

    base =
      if sort_by != "total_revenue" or sort_dir != "desc" do
        base |> Map.put(:sort_by, sort_by) |> Map.put(:sort_dir, sort_dir)
      else
        base
      end

    base
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == "" end)
    |> Map.new()
  end

  defp date_to_string(nil), do: nil
  defp date_to_string(%Date{} = d), do: Date.to_iso8601(d)

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  # Render

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-full flex flex-col bg-base-200" id="revenue-by-product-report" phx-hook="DownloadUrl">
      <%!-- Header --%>
      <div class="px-6 py-4 bg-base-100 border-b border-neutral">
        <div class="flex items-center justify-between gap-4">
          <div>
            <h1 class="text-xl font-semibold text-base-content">Financial Reports</h1>
            <ReportComponents.report_tabs active={:revenue_by_product} preset={ReportPeriod.preset_to_param(@report_period_preset)} />
          </div>
        </div>
      </div>

      <%!-- Controls Bar --%>
      <FilterPanel.filter_panel id="revenue-by-product-report-filters" label="Report Controls">
        <div class="flex flex-col gap-3 md:flex-row md:flex-wrap md:items-end md:gap-4">
          <%!-- Period Preset --%>
          <div class="min-w-[200px]">
            <label class="block text-xs font-medium text-base-content/60 mb-1">Report Period</label>
            <.live_component
              module={SearchableSelect}
              id="report-period-select"
              name="report_period"
              value={ReportPeriod.preset_to_param(@report_period_preset)}
              options={ReportComponents.preset_options()}
              placeholder="Search periods..."
              on_select="preset_selected"
              allow_clear={false}
            />
          </div>

          <%!-- Date Range Picker --%>
          <.live_component
            module={DateRangePicker}
            id="report-date-range"
            from_key={:start_date}
            to_key={:end_date}
            from_value={date_to_string(@start_date)}
            to_value={date_to_string(@end_date)}
            label="Date Range"
            filter_event="report_date_changed"
          />
        </div>
      </FilterPanel.filter_panel>

      <%!-- Report Body --%>
      <div class="flex-1 overflow-y-auto p-6">
        <.product_report
          report={@report}
          company_name={@tenant.name}
          start_date={@start_date}
          end_date={@end_date}
          sort_by={@sort_by}
          sort_dir={@sort_dir}
        />
      </div>
    </div>
    """
  end

  # Revenue by Product Report Component

  attr(:report, :map)
  attr(:company_name, :string)
  attr(:start_date, :any)
  attr(:end_date, :any)
  attr(:sort_by, :atom)
  attr(:sort_dir, :atom)

  defp product_report(%{report: nil} = assigns) do
    ~H"""
    <div class="bg-base-100 border border-neutral rounded-lg p-8 text-sm text-base-content/60">
      Select a date range to view the Revenue by Product Report.
    </div>
    """
  end

  defp product_report(assigns) do
    total_qty =
      Enum.reduce(assigns.report.rows, Decimal.new(0), fn row, acc ->
        Decimal.add(acc, row.total_quantity)
      end)

    assigns = assign(assigns, :total_qty, total_qty)

    ~H"""
    <div class="space-y-6">
      <%!-- Summary Cards --%>
      <div class="grid grid-cols-1 md:grid-cols-3 gap-4">
        <.summary_card
          label={"Total Revenue (#{@report.reporting_currency})"}
          value={format_currency(@report.total_revenue)}
        />
        <.summary_card label="Products / Services" value={to_string(@report.product_count)} />
        <.summary_card label="Total Qty Sold" value={format_quantity(@total_qty)} />
      </div>

      <%!-- Revenue Table --%>
      <div class="bg-base-100 border border-neutral rounded-lg overflow-hidden">
        <div class="px-6 py-4 border-b border-neutral flex items-center justify-between">
          <div>
            <h2 class="text-lg font-bold text-base-content">Revenue by Product</h2>
            <p class="text-sm text-base-content/70 mt-0.5">
              {@company_name} &mdash; {format_date_range(@start_date, @end_date)}
            </p>
          </div>
          <button
            phx-click="export_csv"
            class="px-3 py-1.5 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-full transition-colors flex items-center gap-2"
          >
            <.icon name="hero-document-arrow-down" class="size-4" />
            Export CSV
          </button>
        </div>

        <table class="w-full text-sm">
          <thead>
            <tr class="border-b border-neutral bg-base-200/50">
              <.sort_header column={:product_name} label="Product / Service" sort_by={@sort_by} sort_dir={@sort_dir} align="left" />
              <.sort_header column={:total_quantity} label="Qty Sold" sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:total_revenue} label={"Total Revenue (#{@report.reporting_currency})"} sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:avg_unit_price} label={"Avg Unit Price (#{@report.reporting_currency})"} sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:pct_of_total} label="% of Total" sort_by={@sort_by} sort_dir={@sort_dir} />
            </tr>
          </thead>
          <tbody>
            <%= if @report.rows == [] do %>
              <tr>
                <td colspan="5" class="px-6 py-8 text-center text-base-content/50">
                  No invoice line items found in this period.
                </td>
              </tr>
            <% else %>
              <%= for row <- @report.rows do %>
                <tr class="border-b border-neutral/30 hover:bg-base-200">
                  <td class="px-6 py-2 text-left text-base-content font-medium">{row.product_name}</td>
                  <td class="px-6 py-2 text-right font-mono text-base-content">{format_quantity(row.total_quantity)}</td>
                  <td class="px-6 py-2 text-right font-mono text-base-content">{format_currency(row.total_revenue)}</td>
                  <td class="px-6 py-2 text-right font-mono text-base-content">{format_currency(row.avg_unit_price)}</td>
                  <td class="px-6 py-2 text-right font-mono text-base-content">{format_pct(row.pct_of_total)}</td>
                </tr>
              <% end %>
            <% end %>
          </tbody>
          <%= if @report.rows != [] do %>
            <tfoot>
              <tr class="bg-base-200/60 border-t-2 border-neutral font-bold">
                <td class="px-6 py-2 text-left text-base-content">Total</td>
                <td class="px-6 py-2 text-right font-mono text-base-content">{format_quantity(@total_qty)}</td>
                <td class="px-6 py-2 text-right font-mono text-base-content">{format_currency(@report.total_revenue)}</td>
                <td class="px-6 py-2 text-right font-mono text-base-content"></td>
                <td class="px-6 py-2 text-right font-mono text-base-content">100.0%</td>
              </tr>
            </tfoot>
          <% end %>
        </table>
      </div>
    </div>
    """
  end

  attr(:label, :string, required: true)
  attr(:value, :string, required: true)

  defp summary_card(assigns) do
    ~H"""
    <div class="bg-base-100 border border-neutral rounded-lg px-5 py-4">
      <p class="text-xs font-medium text-base-content/60 uppercase tracking-wide">{@label}</p>
      <p class="mt-1 text-2xl font-bold text-base-content">{@value}</p>
    </div>
    """
  end

  attr(:column, :atom, required: true)
  attr(:label, :string, required: true)
  attr(:sort_by, :atom, required: true)
  attr(:sort_dir, :atom, required: true)
  attr(:align, :string, default: "right")

  defp sort_header(assigns) do
    active = assigns.column == assigns.sort_by

    assigns =
      assigns
      |> assign(:active, active)
      |> assign(
        :icon,
        if(active and assigns.sort_dir == :desc, do: "hero-chevron-down", else: "hero-chevron-up")
      )

    ~H"""
    <th
      class={"px-6 py-2 font-medium text-base-content/70 cursor-pointer hover:text-base-content select-none #{if @align == "left", do: "text-left", else: "text-right w-28"}"}
      phx-click="sort"
      phx-value-column={@column}
    >
      <span class="inline-flex items-center gap-1">
        {@label}
        <%= if @active do %>
          <.icon name={@icon} class="size-3" />
        <% end %>
      </span>
    </th>
    """
  end

  # Helpers

  defp format_currency(%Decimal{} = amount) do
    amount
    |> Decimal.round(2)
    |> CldrNumber.to_string!(format: :standard, fractional_digits: 2)
  end

  defp format_currency(_), do: "0.00"

  defp format_quantity(%Decimal{} = qty) do
    if Decimal.eq?(qty, Decimal.round(qty, 0)) do
      qty |> Decimal.round(0) |> Decimal.to_string()
    else
      qty |> Decimal.round(2) |> Decimal.to_string()
    end
  end

  defp format_quantity(_), do: "0"

  defp format_pct(val) when is_float(val), do: "#{Float.round(val, 1)}%"
  defp format_pct(val), do: "#{val}%"

  defp format_date_range(nil, _), do: "-"
  defp format_date_range(_, nil), do: "-"

  defp format_date_range(%Date{} = start_date, %Date{} = end_date) do
    start_month = Calendar.strftime(start_date, "%B")
    end_month = Calendar.strftime(end_date, "%B")

    cond do
      start_date.year != end_date.year ->
        "#{start_month} #{start_date.year} - #{end_month} #{end_date.year}"

      start_date.month == end_date.month ->
        "#{start_month} #{start_date.day}-#{end_date.day}, #{start_date.year}"

      true ->
        "#{start_month} - #{end_month}, #{start_date.year}"
    end
  end
end
