# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.PDF.ReconciliationReportPDF do
  @moduledoc """
  Generates PDF documents for Reconciliation Reports using Typst.
  """

  alias Backfill.PDF.Helpers

  @template_dir Path.join(
                  :code.priv_dir(:backfill_core) |> to_string(),
                  "pdf/templates"
                )
  @external_resource Path.join(@template_dir, "reconciliation_report.typ")
  @template EEx.compile_string(File.read!(Path.join(@template_dir, "reconciliation_report.typ")))

  @spec generate(map(), keyword()) :: {:ok, binary()} | {:error, term()}
  def generate(report_data, opts \\ []) do
    company_name = Keyword.get(opts, :company_name, "")
    assigns = build_assigns(report_data, company_name)
    {markup, _} = Code.eval_quoted(@template, assigns: assigns)
    Helpers.render_to_pdf(markup)
  end

  defp build_assigns(data, company_name) do
    currency = data.statement_currency

    %{
      company_name_markup: company_name_markup(company_name),
      account_name: escape(data.account_name),
      date_range:
        "#{Helpers.format_date(data.statement_start_date)} to #{Helpers.format_date(data.statement_end_date)}",
      status_badge: render_status(data.difference),
      statement_balance: Helpers.format_amount(data.statement_balance, currency),
      cleared_section:
        render_transaction_section(
          "Cleared Transactions",
          data.cleared_transactions,
          data.cleared_total,
          currency
        ),
      outstanding_section:
        render_transaction_section(
          "Outstanding Items",
          data.outstanding_transactions,
          nil,
          currency
        ),
      opening_balance: Helpers.format_amount(data.opening_balance, currency),
      cleared_total: Helpers.format_amount(data.cleared_total, currency),
      cleared_balance: Helpers.format_amount(data.cleared_balance, currency),
      statement_balance_summary: Helpers.format_amount(data.statement_balance, currency),
      difference: Helpers.format_amount(data.difference, currency),
      difference_color:
        if(Decimal.eq?(data.difference, Decimal.new(0)),
          do: ~s'rgb("#166534")',
          else: ~s'rgb("#dc2626")'
        ),
      metadata_section: render_metadata(data),
      generated_at: Helpers.format_datetime(DateTime.utc_now())
    }
  end

  defp company_name_markup(""), do: ""

  defp company_name_markup(name) do
    "#text(size: 11pt, weight: \"medium\", fill: rgb(\"#6b7280\"))[#{escape(name)}]\n"
  end

  defp render_status(difference) do
    if Decimal.eq?(difference, Decimal.new(0)) do
      ~s'#box(fill: rgb("#dcfce7"), inset: (x: 10pt, y: 6pt), radius: 5pt)[#text(weight: "medium", size: 10pt, fill: rgb("#166534"))[✓ Balanced]]'
    else
      ~s'#box(fill: rgb("#fef3c7"), inset: (x: 10pt, y: 6pt), radius: 5pt)[#text(weight: "medium", size: 10pt, fill: rgb("#92400e"))[⚠ Unbalanced]]'
    end
  end

  defp render_transaction_section(title, transactions, total, currency) do
    if Enum.empty?(transactions) do
      """
      #block(inset: (x: 5pt), text(weight: "bold", size: 10pt, fill: rgb("#374151"))[#{escape(title)} (0)])
      #v(5pt)
      #block(inset: (x: 5pt), text(size: 9pt, fill: rgb("#9ca3af"), style: "italic")[No items])
      """
    else
      rows =
        transactions
        |> Enum.map_join("\n    ", fn txn ->
          amount = transaction_net_amount(txn)
          memo = txn.line_memo || txn.entry_memo || "-"

          """
          table.cell(stroke: (bottom: 0.5pt + rgb("#f3f4f6")))[#{Helpers.format_date(txn.entry_date)}],
            table.cell(stroke: (bottom: 0.5pt + rgb("#f3f4f6")))[#{escape(memo)}],
            table.cell(stroke: (bottom: 0.5pt + rgb("#f3f4f6")), align: right)[#text(font: ("IBM Plex Mono", "Courier New"))[#{Helpers.format_amount(amount, currency)}]],
          """
        end)

      total_row =
        if total do
          """
          table.cell(stroke: (top: 1pt + rgb("#e5e7eb")), fill: rgb("#f9fafb"), colspan: 2)[#text(weight: "bold")[Total]],
            table.cell(stroke: (top: 1pt + rgb("#e5e7eb")), fill: rgb("#f9fafb"), align: right)[#text(weight: "bold", font: ("IBM Plex Mono", "Courier New"))[#{Helpers.format_amount(total, currency)}]],
          """
        else
          ""
        end

      """
      #block(inset: (x: 5pt), text(weight: "bold", size: 10pt, fill: rgb("#374151"))[#{escape(title)} (#{length(transactions)})])
      #v(5pt)
      #table(
        columns: (auto, 1fr, 120pt),
        stroke: none,
        inset: (x: 5pt, y: 6pt),
        table.header(
          table.cell(fill: rgb("#f9fafb"), stroke: (bottom: 1pt + rgb("#e5e7eb")))[
            #text(size: 7.5pt, weight: 400, fill: rgb("#6b7280"), tracking: 0.5pt)[DATE]
          ],
          table.cell(fill: rgb("#f9fafb"), stroke: (bottom: 1pt + rgb("#e5e7eb")))[
            #text(size: 7.5pt, weight: 400, fill: rgb("#6b7280"), tracking: 0.5pt)[MEMO]
          ],
          table.cell(fill: rgb("#f9fafb"), stroke: (bottom: 1pt + rgb("#e5e7eb")), align: right)[
            #text(size: 7.5pt, weight: 400, fill: rgb("#6b7280"), tracking: 0.5pt)[AMOUNT]
          ],
        ),
        #{rows}
        #{total_row}
      )
      """
    end
  end

  defp render_metadata(data) do
    parts = []

    parts =
      if data.adjustment_je_id do
        parts ++
          [
            "Adjustment Entry: #text(font: \"Courier New\")[#{escape(String.slice(data.adjustment_je_id, 0, 8))}]"
          ]
      else
        parts
      end

    parts =
      if data.completed_at do
        parts ++ ["Completed: #{Helpers.format_datetime(data.completed_at)}"]
      else
        parts
      end

    if parts == [] do
      ""
    else
      lines = Enum.join(parts, "\n  #linebreak()\n  ")

      """

      #v(12pt)
      #text(size: 9pt, fill: rgb("#6b7280"))[
        #{lines}
      ]
      """
    end
  end

  defp transaction_net_amount(txn) do
    zero = Decimal.new(0)

    cond do
      txn.debit_amount && Decimal.gt?(txn.debit_amount, zero) ->
        txn.debit_amount

      txn.credit_amount && Decimal.gt?(txn.credit_amount, zero) ->
        Decimal.negate(txn.credit_amount)

      true ->
        zero
    end
  end

  defdelegate escape(text), to: Helpers
end
