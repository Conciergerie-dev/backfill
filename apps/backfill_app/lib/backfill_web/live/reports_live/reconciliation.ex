# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ReportsLive.Reconciliation do
  @moduledoc """
  Individual reconciliation report page.

  Shows a full-page reconciliation report with cleared/outstanding transactions
  and PDF export.
  """
  use BackfillWeb, :live_view

  alias Backfill.Domains.Banking
  alias Backfill.Ledger.Queries.AccountBalance
  alias Backfill.Ledger.Reports.Export, as: ReportExport
  alias BackfillWeb.CsvExportDownloadController, as: ExportDownloads
  alias BackfillWeb.ReportsLive.Components, as: ReportComponents

  import BackfillWeb.Helpers.Formatting,
    only: [format_currency: 2, format_date: 1, format_datetime: 1]

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.selected_tenant

    socket =
      socket
      |> assign(:tenant, tenant)
      |> assign(:current_page, :financial_reports)
      |> assign(:page_title, "Reconciliation Report")
      |> assign(:reconciliation, nil)
      |> assign(:account, nil)
      |> assign(:cleared, [])
      |> assign(:outstanding, [])
      |> assign(:cleared_total, Decimal.new(0))
      |> assign(:opening, Decimal.new(0))
      |> assign(:cleared_balance, Decimal.new(0))
      |> assign(:statement_balance, Decimal.new(0))
      |> assign(:difference, Decimal.new(0))

    {:ok, socket}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    {:noreply, load_reconciliation(socket, id)}
  end

  defp load_reconciliation(socket, id) do
    tenant = socket.assigns.tenant

    case Banking.get_bank_reconciliation(id, tenant: tenant.id) do
      {:ok, reconciliation} ->
        reconciliation = Ash.load!(reconciliation, [:gl_account], tenant: tenant.id)
        account = reconciliation.gl_account

        # Load transactions for the statement period
        register =
          AccountBalance.transactions_by_id(
            tenant.id,
            reconciliation.gl_account_id,
            reconciliation.statement_start_date,
            reconciliation.statement_end_date,
            page_size: 200,
            sort_order: :asc
          )

        compute_report_data(socket, reconciliation, account, register.transactions)

      {:error, _} ->
        socket
        |> put_flash(:error, "Reconciliation not found")
        |> push_navigate(to: ~p"/reports/reconciliation")
    end
  end

  defp compute_report_data(socket, reconciliation, account, transactions) do
    reconciled_ids = MapSet.new(reconciliation.reconciled_transaction_ids || [])
    zero = Decimal.new(0)

    cleared =
      transactions
      |> Enum.filter(fn txn ->
        MapSet.member?(reconciled_ids, txn.entry_id) and
          txn.entry_status not in [:reversed, :pending_reversal] and
          is_nil(txn.reverses_entry_id)
      end)
      |> Enum.sort_by(& &1.entry_date, Date)

    outstanding =
      transactions
      |> Enum.filter(fn txn ->
        not MapSet.member?(reconciled_ids, txn.entry_id) and
          txn.entry_status not in [:reversed, :pending_reversal] and
          is_nil(txn.reverses_entry_id)
      end)
      |> Enum.sort_by(& &1.entry_date, Date)

    cleared_total =
      Enum.reduce(cleared, zero, fn txn, acc ->
        debit = txn.debit_amount || zero
        credit = txn.credit_amount || zero
        acc |> Decimal.add(debit) |> Decimal.sub(credit)
      end)

    opening = reconciliation.beginning_balance || zero
    cleared_balance = Decimal.add(opening, cleared_total)
    statement_balance = reconciliation.statement_ending_balance || zero
    difference = Decimal.sub(statement_balance, cleared_balance)

    socket
    |> assign(:reconciliation, reconciliation)
    |> assign(:account, account)
    |> assign(
      :page_title,
      "Reconciliation • #{(account && account.name) || String.slice(reconciliation.id, 0, 8)}"
    )
    |> assign(:cleared, cleared)
    |> assign(:outstanding, outstanding)
    |> assign(:cleared_total, cleared_total)
    |> assign(:opening, opening)
    |> assign(:cleared_balance, cleared_balance)
    |> assign(:statement_balance, statement_balance)
    |> assign(:difference, difference)
  end

  @impl true
  def handle_event("export_pdf", _, socket) do
    reconciliation = socket.assigns.reconciliation

    if is_nil(reconciliation) do
      {:noreply, put_flash(socket, :error, "No report to export")}
    else
      tenant = socket.assigns.tenant
      account = socket.assigns.account

      report_data = %{
        account_name: (account && account.name) || "Unknown",
        statement_start_date: reconciliation.statement_start_date,
        statement_end_date: reconciliation.statement_end_date,
        statement_balance: socket.assigns.statement_balance,
        opening_balance: socket.assigns.opening,
        cleared_transactions: socket.assigns.cleared,
        outstanding_transactions: socket.assigns.outstanding,
        cleared_total: socket.assigns.cleared_total,
        cleared_balance: socket.assigns.cleared_balance,
        difference: socket.assigns.difference,
        statement_currency: reconciliation.statement_currency,
        functional_currency: reconciliation.functional_currency,
        functional_statement_balance: reconciliation.functional_statement_ending_balance,
        functional_book_balance: reconciliation.functional_ending_book_balance,
        functional_difference: reconciliation.functional_difference,
        fx_residual: reconciliation.fx_residual,
        adjustment_je_id: reconciliation.adjustment_je_id,
        completed_at: reconciliation.completed_at
      }

      case ReportExport.export_reconciliation_pdf(tenant, report_data,
             company_name: tenant.name || ""
           ) do
        {:ok, export_id, file_name} ->
          download_url = ExportDownloads.pdf_download_url(tenant.id, export_id, file_name)

          {:noreply,
           socket
           |> push_event("download_url", %{url: download_url})
           |> put_flash(:success, "PDF exported")}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Failed to generate PDF: #{inspect(reason)}")}
      end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-full flex flex-col bg-base-200" id="reconciliation-report" phx-hook="DownloadUrl">
      <%!-- Header --%>
      <div class="px-6 py-4 bg-base-100 border-b border-neutral">
        <div class="flex items-center justify-between gap-4">
          <div>
            <h1 class="text-xl font-semibold text-base-content">Financial Reports</h1>
            <ReportComponents.report_tabs active={:reconciliation} />
          </div>
        </div>
      </div>

      <%!-- Content --%>
      <div class="flex-1 overflow-y-auto p-6">
        <%= if @reconciliation do %>
          <div class="mb-4">
            <.link navigate={~p"/reports/reconciliation"} class="text-sm text-primary hover:text-primary/80 flex items-center gap-1">
              <.icon name="hero-arrow-left" class="size-4" /> Back to Reconciliation History
            </.link>
          </div>

          <div class="bg-base-100 border border-neutral rounded-lg overflow-hidden">
            <%!-- Report Header --%>
            <div class="px-6 py-4 border-b border-neutral relative">
              <div class="text-center">
                <h2 class="text-lg font-bold text-base-content">Reconciliation Report</h2>
                <p class="text-sm text-base-content/70 mt-0.5">
                  {if @account, do: @account.name, else: "Unknown Account"}
                </p>
                <p class="text-sm text-base-content/60 mt-0.5">
                  {format_date(@reconciliation.statement_start_date)} to {format_date(@reconciliation.statement_end_date)}
                </p>
              </div>
              <div class="mt-4 flex justify-center lg:absolute lg:right-6 lg:top-4 lg:mt-0 lg:justify-end">
                <button
                  phx-click="export_pdf"
                  class="flex shrink-0 items-center gap-2 whitespace-nowrap rounded-full bg-base-200 px-3 py-1.5 text-sm font-medium text-base-content transition-colors hover:bg-base-300"
                >
                  <.icon name="hero-document-arrow-down" class="size-4" />
                  Export PDF
                </button>
              </div>
            </div>

            <div class="p-6 space-y-6">
              <%!-- Statement Balance --%>
              <div class="flex justify-between items-center bg-base-200 rounded-lg p-4">
                <span class="text-sm font-medium">Statement Ending Balance</span>
                <span class="font-mono font-bold text-lg">
                  {format_currency(@statement_balance, @reconciliation.statement_currency)}
                </span>
              </div>

              <%!-- Cleared Transactions --%>
              <div>
                <h3 class="text-sm font-semibold text-base-content/70 mb-2">
                  Cleared Transactions ({length(@cleared)})
                </h3>
                <%= if length(@cleared) > 0 do %>
                  <div class="border border-neutral/30 rounded-lg overflow-hidden">
                    <table class="w-full text-sm">
                      <thead class="bg-base-200/50">
                        <tr class="text-left text-xs text-base-content/60 uppercase">
                          <th class="px-4 py-2">Date</th>
                          <th class="px-4 py-2">Memo</th>
                          <th class="px-4 py-2 text-right">Amount</th>
                        </tr>
                      </thead>
                      <tbody>
                        <%= for txn <- @cleared do %>
                          <tr class="border-t border-neutral/20">
                            <td class="px-4 py-1.5 text-base-content/70">{format_date(txn.entry_date)}</td>
                            <td class="px-4 py-1.5 truncate max-w-[400px]">{txn.line_memo || txn.entry_memo || "-"}</td>
                            <td class="px-4 py-1.5 text-right font-mono">
                              <.transaction_amount
                                txn={txn}
                                currency={@reconciliation.statement_currency}
                              />
                            </td>
                          </tr>
                        <% end %>
                      </tbody>
                      <tfoot>
                        <tr class="border-t border-neutral/30 bg-base-200/30">
                          <td colspan="2" class="px-4 py-2 font-medium text-sm">Cleared Total</td>
                          <td class="px-4 py-2 text-right font-mono font-medium">
                            {format_currency(@cleared_total, @reconciliation.statement_currency)}
                          </td>
                        </tr>
                      </tfoot>
                    </table>
                  </div>
                <% else %>
                  <p class="text-sm text-base-content/50 italic">No cleared transactions</p>
                <% end %>
              </div>

              <%!-- Outstanding Items --%>
              <div>
                <h3 class="text-sm font-semibold text-base-content/70 mb-2">
                  Outstanding Items ({length(@outstanding)})
                </h3>
                <%= if length(@outstanding) > 0 do %>
                  <div class="border border-neutral/30 rounded-lg overflow-hidden">
                    <table class="w-full text-sm">
                      <thead class="bg-base-200/50">
                        <tr class="text-left text-xs text-base-content/60 uppercase">
                          <th class="px-4 py-2">Date</th>
                          <th class="px-4 py-2">Memo</th>
                          <th class="px-4 py-2 text-right">Amount</th>
                        </tr>
                      </thead>
                      <tbody>
                        <%= for txn <- @outstanding do %>
                          <tr class="border-t border-neutral/20">
                            <td class="px-4 py-1.5 text-base-content/70">{format_date(txn.entry_date)}</td>
                            <td class="px-4 py-1.5 truncate max-w-[400px]">{txn.line_memo || txn.entry_memo || "-"}</td>
                            <td class="px-4 py-1.5 text-right font-mono">
                              <.transaction_amount
                                txn={txn}
                                currency={@reconciliation.statement_currency}
                              />
                            </td>
                          </tr>
                        <% end %>
                      </tbody>
                    </table>
                  </div>
                <% else %>
                  <p class="text-sm text-base-content/50 italic">No outstanding items</p>
                <% end %>
              </div>

              <%!-- Summary --%>
              <div class="border border-neutral/30 rounded-lg p-4 space-y-2">
                <h3 class="text-sm font-semibold text-base-content/70 mb-3">Summary</h3>
                <div class="flex justify-between text-sm">
                  <span class="text-base-content/60">Opening Balance</span>
                  <span class="font-mono">
                    {format_currency(@opening, @reconciliation.statement_currency)}
                  </span>
                </div>
                <div class="flex justify-between text-sm">
                  <span class="text-base-content/60">+ Cleared Items</span>
                  <span class="font-mono">
                    {format_currency(@cleared_total, @reconciliation.statement_currency)}
                  </span>
                </div>
                <div class="flex justify-between text-sm border-t border-neutral/30 pt-2">
                  <span class="font-medium">= Cleared Balance</span>
                  <span class="font-mono font-medium">
                    {format_currency(@cleared_balance, @reconciliation.statement_currency)}
                  </span>
                </div>
                <div class="flex justify-between text-sm">
                  <span class="text-base-content/60">Statement Balance</span>
                  <span class="font-mono">
                    {format_currency(@statement_balance, @reconciliation.statement_currency)}
                  </span>
                </div>
                <div class="flex justify-between text-sm border-t border-neutral/30 pt-2">
                  <span class="font-medium">Difference</span>
                  <span class={["font-mono font-bold", if(Decimal.equal?(@difference, Decimal.new(0)), do: "text-success", else: "text-error")]}>
                    {format_currency(@difference, @reconciliation.statement_currency)}
                  </span>
                </div>
              </div>

              <%!-- Metadata --%>
              <div class="text-sm text-base-content/60 space-y-1">
                <%= if @reconciliation.adjustment_je_id do %>
                  <p>Adjustment Entry: <span class="text-base-content font-mono">{String.slice(@reconciliation.adjustment_je_id, 0, 8)}</span></p>
                <% end %>
                <%= if @reconciliation.completed_at do %>
                  <p>Completed: <span class="text-base-content">{format_datetime(@reconciliation.completed_at)}</span></p>
                <% end %>
              </div>
            </div>
          </div>
        <% else %>
          <div class="bg-base-100 border border-neutral rounded-lg flex flex-col items-center justify-center py-16 text-base-content/50">
            <.icon name="hero-exclamation-circle" class="size-12 mb-3 opacity-50" />
            <p class="text-sm">Reconciliation not found</p>
            <.link navigate={~p"/reports/reconciliation"} class="mt-4 text-sm text-primary hover:underline">
              Back to Reconciliation History
            </.link>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  attr(:txn, :map, required: true)
  attr(:currency, :string, required: true)

  defp transaction_amount(assigns) do
    amount =
      cond do
        assigns.txn.debit_amount && Decimal.gt?(assigns.txn.debit_amount, Decimal.new(0)) ->
          assigns.txn.debit_amount

        assigns.txn.credit_amount && Decimal.gt?(assigns.txn.credit_amount, Decimal.new(0)) ->
          Decimal.negate(assigns.txn.credit_amount)

        true ->
          Decimal.new(0)
      end

    assigns = assign(assigns, :amount, amount)

    ~H"""
    <span class={[Decimal.negative?(@amount) && "text-error"]}>
      {format_currency(@amount, @currency)}
    </span>
    """
  end
end
