# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
# credo:disable-for-this-file Backfill.Credo.Check.Warning.WebLayerHelperProliferation

defmodule BackfillWeb.ReportsLive.ArAging do
  @moduledoc """
  AR Aging report page.

  Groups open invoices by customer into aging buckets with sortable columns,
  expandable customer rows, and CSV export.
  """
  use BackfillWeb, :live_view

  alias Backfill.Ledger.Reports.ArAging, as: ArAgingReport
  alias Backfill.Ledger.Reports.Export, as: ReportExport
  alias Backfill.Ledger.Reports.ReportPeriod
  alias BackfillWeb.Components.FilterPanel
  alias BackfillWeb.Components.SearchableSelect
  alias BackfillWeb.CsvExportDownloadController, as: ExportDownloads
  alias BackfillWeb.Helpers.Formatting
  alias BackfillWeb.ReportsLive.Components, as: ReportComponents

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.selected_tenant

    socket =
      socket
      |> assign(:tenant, tenant)
      |> assign(:current_page, :financial_reports)
      |> assign(:page_title, "AR Aging")
      |> assign(:report_period_preset, :this_month)
      |> assign(:as_of_date, nil)
      |> assign(:report, nil)
      |> assign(:sort_by, :customer_name)
      |> assign(:sort_dir, :asc)
      |> assign(:expanded_customers, MapSet.new())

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

  defp parse_sort_by("total"), do: :total
  defp parse_sort_by("current"), do: :current
  defp parse_sort_by("days_1_30"), do: :days_1_30
  defp parse_sort_by("days_31_60"), do: :days_31_60
  defp parse_sort_by("days_61_90"), do: :days_61_90
  defp parse_sort_by("days_90_plus"), do: :days_90_plus
  defp parse_sort_by(_), do: :customer_name

  defp parse_sort_dir("desc"), do: :desc
  defp parse_sort_dir(_), do: :asc

  defp compute_dates(socket, :custom, params, _today) do
    as_of = parse_date_param(params["as_of"])
    assign(socket, :as_of_date, as_of)
  end

  defp compute_dates(socket, preset, _params, today) do
    as_of = ReportPeriod.as_of_date_for(preset, today)
    assign(socket, :as_of_date, as_of)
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
    {:noreply, push_patch(socket, to: ~p"/reports/ar-aging?#{params}")}
  end

  @impl true
  def handle_event("date_change", params, socket) do
    url_params =
      build_url_params(socket, %{
        preset: "custom",
        as_of: params["as_of_date"]
      })

    {:noreply, push_patch(socket, to: ~p"/reports/ar-aging?#{url_params}")}
  end

  @impl true
  def handle_event("sort", %{"column" => column}, socket) do
    col = String.to_existing_atom(column)

    new_dir =
      if socket.assigns.sort_by == col and socket.assigns.sort_dir == :asc, do: :desc, else: :asc

    params =
      build_url_params(socket, %{sort_by: Atom.to_string(col), sort_dir: Atom.to_string(new_dir)})

    {:noreply, push_patch(socket, to: ~p"/reports/ar-aging?#{params}")}
  end

  @impl true
  def handle_event("toggle_customer", %{"customer-id" => customer_id}, socket) do
    expanded = socket.assigns.expanded_customers

    new_expanded =
      if MapSet.member?(expanded, customer_id) do
        MapSet.delete(expanded, customer_id)
      else
        MapSet.put(expanded, customer_id)
      end

    {:noreply, assign(socket, :expanded_customers, new_expanded)}
  end

  @impl true
  def handle_event("export_ar_aging_csv", _, socket) do
    report = socket.assigns.report

    if is_nil(report) do
      {:noreply, put_flash(socket, :error, "No report to export")}
    else
      tenant = socket.assigns.tenant

      {:ok, export_id, file_name} = ReportExport.export_ar_aging(tenant, report)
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
    {:noreply, push_patch(socket, to: ~p"/reports/ar-aging?#{params}")}
  end

  # Data loading

  defp load_report(socket) do
    case socket.assigns.as_of_date do
      %Date{} = as_of_date ->
        report =
          ArAgingReport.generate(
            socket.assigns.tenant.id,
            as_of_date,
            sort_by: socket.assigns.sort_by,
            sort_dir: socket.assigns.sort_dir
          )

        assign(socket, :report, report)

      _ ->
        assign(socket, :report, nil)
    end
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
        maybe_put(
          base,
          :as_of,
          Map.get(overrides, :as_of, date_to_string(socket.assigns.as_of_date))
        )
      else
        base
      end

    sort_by = Map.get(overrides, :sort_by, Atom.to_string(socket.assigns.sort_by))
    sort_dir = Map.get(overrides, :sort_dir, Atom.to_string(socket.assigns.sort_dir))

    base =
      if sort_by != "customer_name" or sort_dir != "asc" do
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
    <div class="h-full flex flex-col bg-base-200" id="ar-aging-report" phx-hook="DownloadUrl">
      <%!-- Header --%>
      <div class="px-6 py-4 bg-base-100 border-b border-neutral">
        <div class="flex items-center justify-between gap-4">
          <div>
            <h1 class="text-xl font-semibold text-base-content">Financial Reports</h1>
            <ReportComponents.report_tabs active={:ar_aging} preset={ReportPeriod.preset_to_param(@report_period_preset)} />
          </div>
        </div>
      </div>

      <%!-- Controls Bar --%>
      <FilterPanel.filter_panel id="ar-aging-report-filters" label="Report Controls">
        <div class="flex flex-col gap-3 md:flex-row md:flex-wrap md:items-end md:gap-4">
          <%!-- Period Preset (Searchable) --%>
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

          <%!-- As-of Date --%>
          <form phx-change="date_change" class="flex items-end gap-3">
            <div class="min-w-[140px]">
              <label class="block text-xs font-medium text-base-content/60 mb-1">As of</label>
              <input
                type="date"
                name="as_of_date"
                aria-label="Accounts receivable aging as-of date"
                value={date_to_string(@as_of_date)}
                class="input input-sm input-bordered w-full"
              />
            </div>
          </form>
        </div>
      </FilterPanel.filter_panel>

      <%!-- Report Body --%>
      <div class="flex-1 overflow-y-auto p-6">
        <.aging_report
          report={@report}
          company_name={@tenant.name}
          as_of_date={@as_of_date}
          sort_by={@sort_by}
          sort_dir={@sort_dir}
          expanded_customers={@expanded_customers}
        />
      </div>
    </div>
    """
  end

  # AR Aging Report Component

  attr(:report, :map)
  attr(:company_name, :string)
  attr(:as_of_date, :any)
  attr(:sort_by, :atom)
  attr(:sort_dir, :atom)
  attr(:expanded_customers, :any)

  defp aging_report(%{report: nil} = assigns) do
    ~H"""
    <div class="bg-base-100 border border-neutral rounded-lg p-8 text-sm text-base-content/60">
      Select a date to view the AR Aging Report.
    </div>
    """
  end

  defp aging_report(assigns) do
    ~H"""
    <div class="space-y-6">
      <ReportComponents.aging_history_notice report={@report} />
      <%!-- Summary Cards --%>
      <div class="grid grid-cols-1 md:grid-cols-5 gap-4">
        <.summary_card label="Native Outstanding" value={format_native_totals(@report, :total_outstanding)} />
        <.summary_card label="Native Overdue" value={format_native_totals(@report, :total_overdue)} color={if positive?(@report.total_overdue), do: "text-error"} />
        <.summary_card label={"Functional Total (#{@report.functional_currency})"} value={format_functional_total(@report)} />
        <.summary_card label="Avg Days Outstanding" value={format_average(@report.weighted_avg_days_outstanding)} />
        <.summary_card label="Customers" value={to_string(@report.customer_count)} />
      </div>

      <%!-- Aging Table --%>
      <div class="bg-base-100 border border-neutral rounded-lg overflow-hidden">
        <div class="px-6 py-4 border-b border-neutral flex items-center justify-between">
          <div>
            <h2 class="text-lg font-bold text-base-content">AR Aging Report</h2>
            <p class="text-sm text-base-content/70 mt-0.5">
              {@company_name} &mdash; As of {format_date(@as_of_date)}
            </p>
          </div>
          <button
            phx-click="export_ar_aging_csv"
            class="px-3 py-1.5 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-full transition-colors flex items-center gap-2"
          >
            <.icon name="hero-document-arrow-down" class="size-4" />
            Export CSV
          </button>
        </div>

        <table class="w-full text-sm">
          <thead>
            <tr class="border-b border-neutral bg-base-200/50">
              <.sort_header column={:customer_name} label="Customer" sort_by={@sort_by} sort_dir={@sort_dir} align="left" />
              <.sort_header column={:current} label="Current" sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:days_1_30} label="1-30" sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:days_31_60} label="31-60" sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:days_61_90} label="61-90" sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:days_90_plus} label="90+" sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:total} label="Total" sort_by={@sort_by} sort_dir={@sort_dir} />
            </tr>
          </thead>
          <tbody>
            <%= if @report.rows == [] do %>
              <tr>
                <td colspan="7" class="px-6 py-8 text-center text-base-content/50">
                  No open invoices found.
                </td>
              </tr>
            <% else %>
              <%= for row <- @report.rows do %>
                <.customer_row row={row} expanded={MapSet.member?(@expanded_customers, "#{row.customer_id || "unassigned"}:#{row.currency}")} />
              <% end %>
            <% end %>
          </tbody>
          <%= if @report.rows != [] do %>
            <tfoot>
              <tr class="bg-base-200/60 border-t-2 border-neutral font-bold">
                <td class="px-6 py-2 text-left text-base-content">Totals by currency</td>
                <td colspan="6" class="px-6 py-2 text-right font-mono text-base-content">
                  {format_native_totals(@report, :total_outstanding)}
                </td>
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
  attr(:color, :string, default: nil)

  defp summary_card(assigns) do
    ~H"""
    <div class="bg-base-100 border border-neutral rounded-lg px-5 py-4">
      <p class="text-xs font-medium text-base-content/60 uppercase tracking-wide">{@label}</p>
      <p class={"mt-1 text-2xl font-bold #{@color || "text-base-content"}"}>{@value}</p>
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

  attr(:row, :map, required: true)
  attr(:expanded, :boolean, required: true)

  defp customer_row(assigns) do
    ~H"""
    <tr
      class="border-b border-neutral/30 cursor-pointer hover:bg-base-200"
      phx-click="toggle_customer"
      phx-value-customer-id={"#{@row.customer_id || "unassigned"}:#{@row.currency}"}
    >
      <td class="px-6 py-2 text-left text-base-content font-medium">
        <span class="inline-flex items-center gap-2">
          <.icon
            name={if @expanded, do: "hero-chevron-down", else: "hero-chevron-right"}
            class="size-3.5 text-base-content/50"
          />
          {@row.customer_name}
          <span class="text-xs text-base-content/50">({@row.invoice_count})</span>
          <span class="badge badge-ghost badge-sm">{@row.currency}</span>
        </span>
      </td>
      <td class="px-6 py-2 text-right font-mono text-base-content">{format_bucket(@row.current, @row.currency)}</td>
      <td class="px-6 py-2 text-right font-mono text-base-content">{format_bucket(@row.days_1_30, @row.currency)}</td>
      <td class="px-6 py-2 text-right font-mono text-base-content">{format_bucket(@row.days_31_60, @row.currency)}</td>
      <td class={"px-6 py-2 text-right font-mono #{bucket_color(:days_61_90, @row.days_61_90)}"}>{format_bucket(@row.days_61_90, @row.currency)}</td>
      <td class={"px-6 py-2 text-right font-mono #{bucket_color(:days_90_plus, @row.days_90_plus)}"}>{format_bucket(@row.days_90_plus, @row.currency)}</td>
      <td class="px-6 py-2 text-right font-mono font-semibold text-base-content">{Formatting.format_currency(@row.total, @row.currency)}</td>
    </tr>
    <%= if @expanded do %>
      <%= for inv <- @row.invoices do %>
        <tr class="border-b border-neutral/20 bg-base-200/30">
          <td class="px-6 py-1.5 pl-14 text-base-content/80 text-xs">
            <span class="font-medium">{inv.document_number || "—"}</span>
            <span class="text-base-content/50 ml-2">
              due {format_date(inv.effective_date)}
              &middot; {inv.days_outstanding}d
            </span>
          </td>
          <td class="px-6 py-1.5 text-right font-mono text-xs text-base-content/70">{if inv.bucket == :current, do: Formatting.format_currency(inv.balance_due, inv.currency), else: "—"}</td>
          <td class="px-6 py-1.5 text-right font-mono text-xs text-base-content/70">{if inv.bucket == :days_1_30, do: Formatting.format_currency(inv.balance_due, inv.currency), else: "—"}</td>
          <td class="px-6 py-1.5 text-right font-mono text-xs text-base-content/70">{if inv.bucket == :days_31_60, do: Formatting.format_currency(inv.balance_due, inv.currency), else: "—"}</td>
          <td class="px-6 py-1.5 text-right font-mono text-xs text-base-content/70">{if inv.bucket == :days_61_90, do: Formatting.format_currency(inv.balance_due, inv.currency), else: "—"}</td>
          <td class="px-6 py-1.5 text-right font-mono text-xs text-base-content/70">{if inv.bucket == :days_90_plus, do: Formatting.format_currency(inv.balance_due, inv.currency), else: "—"}</td>
          <td class="px-6 py-1.5 text-right font-mono text-xs text-base-content/70">{Formatting.format_currency(inv.balance_due, inv.currency)}</td>
        </tr>
      <% end %>
    <% end %>
    """
  end

  # Helpers

  defp format_native_totals(report, field) do
    if map_size(report.totals_by_currency) == 0 do
      Formatting.format_currency(Decimal.new(0), report.functional_currency)
    else
      report.totals_by_currency
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map_join(" · ", fn {currency, totals} ->
        Formatting.format_currency(Map.fetch!(totals, field), currency)
      end)
    end
  end

  defp format_functional_total(%{functional_totals_complete?: true} = report) do
    Formatting.format_currency(
      report.functional_total_outstanding || Decimal.new(0),
      report.functional_currency
    )
  end

  defp format_functional_total(_report), do: "Unavailable pending valuation"

  defp format_average(nil), do: "By currency"
  defp format_average(value), do: value |> Float.round(1) |> to_string()

  defp positive?(%Decimal{} = amount), do: Decimal.positive?(amount)
  defp positive?(_amount), do: false

  defp format_bucket(%Decimal{} = amount, currency) do
    if Decimal.eq?(amount, Decimal.new(0)) do
      "—"
    else
      Formatting.format_currency(amount, currency)
    end
  end

  defp format_bucket(_amount, _currency), do: "—"

  defp bucket_color(:days_61_90, %Decimal{} = amount) do
    if Decimal.gt?(amount, Decimal.new(0)), do: "text-warning", else: "text-base-content"
  end

  defp bucket_color(:days_90_plus, %Decimal{} = amount) do
    if Decimal.gt?(amount, Decimal.new(0)), do: "text-error", else: "text-base-content"
  end

  defp bucket_color(_, _), do: "text-base-content"

  defp format_date(nil), do: "—"
  defp format_date(%Date{} = d), do: Calendar.strftime(d, "%b %d, %Y")
end
