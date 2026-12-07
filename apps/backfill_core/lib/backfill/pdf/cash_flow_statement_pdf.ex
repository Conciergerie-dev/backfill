# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.PDF.CashFlowStatementPDF do
  @moduledoc """
  Generates PDF documents for Statement of Cash Flows reports using Typst.
  """

  alias Backfill.PDF.Helpers

  @template_dir Path.join(
                  :code.priv_dir(:backfill_core) |> to_string(),
                  "pdf/templates"
                )
  @external_resource Path.join(@template_dir, "cash_flow_statement.typ")
  @template EEx.compile_string(File.read!(Path.join(@template_dir, "cash_flow_statement.typ")))

  @spec generate(map(), keyword()) :: {:ok, binary()} | {:error, term()}
  def generate(report, opts \\ []) do
    company_name = Keyword.get(opts, :company_name, "")
    assigns = build_assigns(report, company_name)
    {markup, _} = Code.eval_quoted(@template, assigns: assigns)
    Helpers.render_to_pdf(markup)
  end

  defp build_assigns(report, company_name) do
    currency = report.functional_currency

    method_label =
      if report.accounting_method == :cash, do: "Cash Basis", else: "Accrual Basis"

    %{
      company_name_markup: company_name_markup(company_name),
      start_date: Helpers.format_date(report.start_date),
      end_date: Helpers.format_date(report.end_date),
      method_label: method_label,
      reconciliation_status: render_reconciliation_status(report.reconciled?),
      operating_section: render_operating_section(report, currency),
      investing_section:
        render_activity_section(
          "Investing Activities",
          report.investing.rows,
          "Net Cash Provided by Investing Activities",
          report.investing.total,
          currency
        ),
      financing_section:
        render_activity_section(
          "Financing Activities",
          report.financing.rows,
          "Net Cash Provided by Financing Activities",
          report.financing.total,
          currency
        ),
      net_change_in_cash: Helpers.format_amount(report.net_change_in_cash, currency),
      beginning_cash: Helpers.format_amount(report.beginning_cash, currency),
      ending_cash: Helpers.format_amount(report.ending_cash, currency),
      reconciliation_difference:
        Helpers.format_amount(report.reconciliation_difference, currency),
      generated_at: Helpers.format_datetime(DateTime.utc_now())
    }
  end

  defp company_name_markup(""), do: ""

  defp company_name_markup(name) do
    "#text(size: 11pt, weight: \"medium\", fill: rgb(\"#6b7280\"))[#{escape(name)}]\n"
  end

  defp render_reconciliation_status(true) do
    ~s'#box(fill: rgb("#dcfce7"), inset: (x: 10pt, y: 6pt), radius: 5pt)[#text(weight: "medium", size: 10pt, fill: rgb("#166534"))[Reconciled]]'
  end

  defp render_reconciliation_status(false) do
    ~s'#box(fill: rgb("#fef3c7"), inset: (x: 10pt, y: 6pt), radius: 5pt)[#text(weight: "medium", size: 10pt, fill: rgb("#92400e"))[Unreconciled]]'
  end

  defp render_operating_section(report, currency) do
    adjustment_rows =
      render_rows("Non-Cash Adjustments", report.operating.adjustments, currency)

    working_capital_rows =
      render_rows("Working Capital Changes", report.operating.working_capital, currency)

    """
    #v(10pt)
    #block(inset: (x: 5pt), text(weight: "bold", size: 10pt, fill: rgb("#111827"), tracking: 0.3pt)[OPERATING ACTIVITIES])
    #v(5pt)
    #{render_line_row("Net Income", report.net_income, currency)}
    #{adjustment_rows}
    #{working_capital_rows}
    #{render_total_row("Net Cash Provided by Operating Activities", report.operating.total, currency)}
    """
  end

  defp render_activity_section(title, rows, total_label, total, currency) do
    """
    #v(10pt)
    #block(inset: (x: 5pt), text(weight: "bold", size: 10pt, fill: rgb("#111827"), tracking: 0.3pt)[#{escape(String.upcase(title))}])
    #v(5pt)
    #{render_account_rows(rows, currency)}
    #{render_total_row(total_label, total, currency)}
    """
  end

  defp render_rows(_title, [], _currency), do: ""

  defp render_rows(title, rows, currency) do
    """
    #v(6pt)
    #block(inset: (x: 5pt), text(weight: "bold", size: 9pt, fill: rgb("#374151"))[#{escape(title)}])
    #{render_account_rows(rows, currency)}
    """
  end

  defp render_account_rows([], currency),
    do: render_line_row("No activity", Decimal.new(0), currency)

  defp render_account_rows(rows, currency) do
    Enum.map_join(rows, "", fn row ->
      render_line_row(row.account_name || "", row.amount, currency)
    end)
  end

  defp render_line_row(label, amount, currency) do
    """
    #grid(
      columns: (1fr, 120pt),
      inset: (x: 5pt, y: 6pt),
      [#h(18pt) #{escape(label || "")}],
      [#align(right)[#text(size: 9pt, font: ("IBM Plex Mono", "Courier New"))[#{Helpers.format_amount(amount, currency)}]]],
    )
    #line(length: 100%, stroke: 0.5pt + rgb("#e5e7eb"))
    """
  end

  defp render_total_row(label, amount, currency) do
    """
    #box(fill: rgb("#f3f4f6"), width: 100%, inset: (x: 5pt, y: 8pt), stroke: (top: 1.5pt + rgb("#9ca3af"), bottom: 1.5pt + rgb("#9ca3af")))[
      #grid(
        columns: (1fr, 120pt),
        [#text(weight: "bold", size: 9pt)[#{escape(label)}]],
        [#align(right)[#text(weight: "bold", size: 9pt, font: ("IBM Plex Mono", "Courier New"))[#{Helpers.format_amount(amount, currency)}]]],
      )
    ]
    """
  end

  defdelegate escape(text), to: Helpers
end
