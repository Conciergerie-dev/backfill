# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.SalesTaxLiabilityComponents do
  @moduledoc """
  Components for the Sales Tax Liability report page.
  """
  use BackfillWeb, :html

  alias Backfill.Cldr.Number, as: CldrNumber

  attr(:report, :map)
  attr(:company_name, :string)
  attr(:start_date, :any)
  attr(:end_date, :any)
  attr(:sort_by, :atom)
  attr(:sort_dir, :atom)

  def tax_report(%{report: nil} = assigns) do
    ~H"""
    <div class="bg-base-100 border border-neutral rounded-lg p-8 text-sm text-base-content/60">
      Select a date range to view the Sales Tax Liability Report.
    </div>
    """
  end

  def tax_report(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="grid grid-cols-1 md:grid-cols-3 gap-4">
        <.summary_card label="Tax Collected" value={format_currency(@report.total_tax_collected)} />
        <.summary_card label="Taxable Sales" value={format_optional_currency(@report.total_taxable_sales)} />
        <.summary_card label="Groups" value={to_string(@report.group_count)} />
      </div>

      <div class="bg-base-100 border border-neutral rounded-lg overflow-hidden">
        <div class="px-6 py-4 border-b border-neutral flex items-center justify-between">
          <div>
            <h2 class="text-lg font-bold text-base-content">Sales Tax Liability</h2>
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
              <.sort_header column={:jurisdiction} label="Jurisdiction" sort_by={@sort_by} sort_dir={@sort_dir} align="left" />
              <.sort_header column={:agency} label="Agency" sort_by={@sort_by} sort_dir={@sort_dir} align="left" />
              <.sort_header column={:taxable_sales} label="Taxable Sales" sort_by={@sort_by} sort_dir={@sort_dir} />
              <.sort_header column={:tax_collected} label="Tax Collected" sort_by={@sort_by} sort_dir={@sort_dir} />
              <th class="px-6 py-2 font-medium text-base-content/70 text-right w-24">Documents</th>
            </tr>
          </thead>
          <tbody>
            <%= if @report.rows == [] do %>
              <tr>
                <td colspan="5" class="px-6 py-8 text-center text-base-content/50">
                  No posted sales tax activity found in this period.
                </td>
              </tr>
            <% else %>
              <%= for row <- @report.rows do %>
                <tr class="border-b border-neutral/30 hover:bg-base-200">
                  <td class="px-6 py-2 text-left text-base-content font-medium">{row.jurisdiction}</td>
                  <td class="px-6 py-2 text-left text-base-content">{row.agency}</td>
                  <td class="px-6 py-2 text-right font-mono text-base-content">{format_optional_currency(row.taxable_sales)}</td>
                  <td class="px-6 py-2 text-right font-mono text-base-content">{format_currency(row.tax_collected)}</td>
                  <td class="px-6 py-2 text-right font-mono text-base-content">{row.document_count}</td>
                </tr>
              <% end %>
            <% end %>
          </tbody>
          <%= if @report.rows != [] do %>
            <tfoot>
              <tr class="bg-base-200/60 border-t-2 border-neutral font-bold">
                <td class="px-6 py-2 text-left text-base-content">Total</td>
                <td class="px-6 py-2"></td>
                <td class="px-6 py-2 text-right font-mono text-base-content">{format_optional_currency(@report.total_taxable_sales)}</td>
                <td class="px-6 py-2 text-right font-mono text-base-content">{format_currency(@report.total_tax_collected)}</td>
                <td class="px-6 py-2"></td>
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

  def summary_card(assigns) do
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

  def sort_header(assigns) do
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
      class={"px-6 py-2 font-medium text-base-content/70 cursor-pointer hover:text-base-content select-none #{if @align == "left", do: "text-left", else: "text-right w-32"}"}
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

  defp format_currency(%Decimal{} = amount) do
    amount
    |> Decimal.round(2)
    |> CldrNumber.to_string!(format: :standard, fractional_digits: 2)
  end

  defp format_currency(_), do: "0.00"

  defp format_optional_currency(nil), do: "-"
  defp format_optional_currency(%Decimal{} = amount), do: format_currency(amount)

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
