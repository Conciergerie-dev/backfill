# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.InvoicePreview do
  @moduledoc """
  Live invoice preview component for the fullscreen editor.

  Renders a paper-like preview that updates reactively as form data changes.
  Styling matches the PDF output for consistency.
  """
  use Phoenix.Component

  import BackfillWeb.Components.AddressDisplay

  alias BackfillWeb.Components.TransactionTotalsPanel
  alias BackfillWeb.Helpers.Formatting

  attr(:form_data, :map, required: true, doc: "Current form data")
  attr(:customer, :map, default: nil, doc: "Selected customer")
  attr(:line_items, :list, default: [], doc: "List of line items")
  attr(:tenant, :map, default: nil, doc: "Current tenant")
  attr(:calculation, :map, default: nil, doc: "Draft calculation result")
  attr(:calculation_stale?, :boolean, default: false, doc: "Whether calculation is stale")

  def invoice_preview(assigns) do
    ~H"""
    <div class="bg-white rounded-lg shadow-lg border border-neutral/20 max-w-2xl mx-auto">
      <%!-- Paper content with padding --%>
      <div class="p-8">
        <%!-- Header --%>
        <div class="flex justify-between items-start mb-10">
          <div>
            <h1 class="text-2xl font-semibold text-gray-900">Invoice</h1>
          </div>
          <div class="text-right">
            <h2 class="text-xl font-semibold text-primary mb-1">
              {display_document_number(@form_data)}
            </h2>
            <p class="text-sm text-gray-500">
              {format_date(@form_data["issued_at"])}
            </p>
          </div>
        </div>

        <%!-- Addresses Row --%>
        <div class="flex gap-10 mb-10">
          <%!-- Bill To --%>
          <div class="flex-1">
            <h3 class="text-[10px] font-semibold uppercase tracking-wider text-gray-400 mb-2">
              Bill To
            </h3>
            <%= if @customer do %>
              <div class="text-sm space-y-0.5">
                <p class="font-medium text-gray-900">{@customer.name}</p>
                <%= if @customer.company_name do %>
                  <p class="text-gray-700">{@customer.company_name}</p>
                <% end %>
                <.address_display
                  address={Backfill.Addresses.CalculatorInput.default_billing(@customer)}
                  class="text-gray-700"
                />
                <%= if @customer.email do %>
                  <p class="text-gray-500">{@customer.email}</p>
                <% end %>
              </div>
            <% else %>
              <p class="text-sm text-gray-400 italic">No customer selected</p>
            <% end %>
          </div>

          <%!-- Invoice Details --%>
          <div class="flex-1">
            <h3 class="text-[10px] font-semibold uppercase tracking-wider text-gray-400 mb-2">
              Invoice Details
            </h3>
            <div class="text-sm space-y-0.5">
              <p>
                <span class="text-gray-500">Status:</span>
                <span class={[
                  "ml-2 inline-block px-2 py-0.5 rounded-full text-xs font-medium",
                  status_class(@form_data["status"])
                ]}>
                  {String.capitalize(@form_data["status"] || "draft")}
                </span>
              </p>
              <p>
                <span class="text-gray-500">Due Date:</span>
                <span class="ml-2 text-gray-900">{format_date(@form_data["due_at"])}</span>
              </p>
              <p>
                <span class="text-gray-500">Currency:</span>
                <span class="ml-2 text-gray-900">{@form_data["currency"] || "Unknown currency"}</span>
              </p>
            </div>
          </div>
        </div>

        <%!-- Details Grid (optional compact view) --%>
        <div class="grid grid-cols-4 gap-4 mb-10 p-4 bg-gray-50 rounded-lg">
          <div>
            <label class="block text-[10px] font-semibold uppercase tracking-wider text-gray-400 mb-1">
              Invoice Date
            </label>
            <span class="text-sm font-medium text-gray-900">
              {format_date(@form_data["issued_at"])}
            </span>
          </div>
          <div>
            <label class="block text-[10px] font-semibold uppercase tracking-wider text-gray-400 mb-1">
              Due Date
            </label>
            <span class="text-sm font-medium text-gray-900">
              {format_date(@form_data["due_at"])}
            </span>
          </div>
          <div>
            <label class="block text-[10px] font-semibold uppercase tracking-wider text-gray-400 mb-1">
              Terms
            </label>
            <span class="text-sm font-medium text-gray-900">
              {format_terms(@form_data["terms"])}
            </span>
          </div>
          <div>
            <label class="block text-[10px] font-semibold uppercase tracking-wider text-gray-400 mb-1">
              Currency
            </label>
            <span class="text-sm font-medium text-gray-900">
              {@form_data["currency"] || "Unknown currency"}
            </span>
          </div>
        </div>

        <%!-- Line Items Table --%>
        <table class="w-full mb-6">
          <thead>
            <tr class="border-b border-gray-200">
              <th class="text-left text-[10px] font-semibold uppercase tracking-wider text-gray-400 py-3 px-2">
                Description
              </th>
              <th class="text-right text-[10px] font-semibold uppercase tracking-wider text-gray-400 py-3 px-2">
                Qty
              </th>
              <th class="text-right text-[10px] font-semibold uppercase tracking-wider text-gray-400 py-3 px-2">
                Rate
              </th>
              <th class="text-right text-[10px] font-semibold uppercase tracking-wider text-gray-400 py-3 px-2">
                Amount
              </th>
            </tr>
          </thead>
          <tbody>
            <%= if Enum.empty?(@line_items) || all_empty?(@line_items) do %>
              <tr>
                <td colspan="4" class="py-4 text-center text-sm text-gray-400 italic">
                  No line items yet
                </td>
              </tr>
            <% else %>
              <%= for line <- @line_items do %>
                <%= if has_content?(line) do %>
                  <tr class="border-b border-gray-100">
                    <td class="py-3 px-2 text-sm text-gray-900">
                      {line["description"] || "—"}
                    </td>
                    <td class="py-3 px-2 text-sm text-gray-900 text-right">
                      {line["quantity"] || "1"}
                    </td>
                    <td class="py-3 px-2 text-sm text-gray-900 text-right">
                      {Formatting.format_currency(parse_decimal(line["rate"]), @form_data["currency"])}
                    </td>
                    <td class="py-3 px-2 text-sm text-gray-900 text-right">
                      {Formatting.format_currency(calculate_line_amount(line), @form_data["currency"])}
                    </td>
                  </tr>
                <% end %>
              <% end %>
            <% end %>
          </tbody>
        </table>

        <TransactionTotalsPanel.transaction_totals_panel
          title="Totals"
          variant={:preview}
          calculation={@calculation}
          currency={@form_data["currency"]}
          line_items={@line_items}
          stale={@calculation_stale?}
        />
      </div>

      <%!-- Footer --%>
      <div class="px-8 py-4 border-t border-gray-100 text-center">
        <p class="text-[10px] text-gray-400">
          Preview — Generated by Backfill
        </p>
      </div>
    </div>
    """
  end

  defp display_document_number(%{"document_number" => num}) when num not in [nil, ""], do: num
  defp display_document_number(_), do: "INV-XXXX"

  defp format_date(nil), do: "—"
  defp format_date(""), do: "—"

  defp format_date(date_string) when is_binary(date_string) do
    case Date.from_iso8601(date_string) do
      {:ok, date} -> Calendar.strftime(date, "%B %d, %Y")
      _ -> date_string
    end
  end

  defp format_date(%Date{} = date), do: Calendar.strftime(date, "%B %d, %Y")
  defp format_date(_), do: "—"

  defp format_terms("due_on_receipt"), do: "Due on Receipt"
  defp format_terms("net_15"), do: "Net 15"
  defp format_terms("net_30"), do: "Net 30"
  defp format_terms("net_60"), do: "Net 60"
  defp format_terms(nil), do: "—"
  defp format_terms(other), do: other

  defp status_class("draft"), do: "bg-gray-100 text-gray-600"
  defp status_class("open"), do: "bg-blue-100 text-blue-700"
  defp status_class("paid"), do: "bg-green-100 text-green-700"
  defp status_class("void"), do: "bg-red-100 text-red-700"
  defp status_class(_), do: "bg-gray-100 text-gray-600"

  defp calculate_line_amount(line) do
    # Use direct amount if provided, otherwise calculate from qty * rate
    case parse_decimal(line["amount"]) do
      nil ->
        qty = parse_decimal(line["quantity"]) || Decimal.new(1)
        rate = parse_decimal(line["rate"]) || Decimal.new(0)
        Decimal.mult(qty, rate)

      %Decimal{} = amount ->
        if Decimal.eq?(amount, 0) do
          qty = parse_decimal(line["quantity"]) || Decimal.new(1)
          rate = parse_decimal(line["rate"]) || Decimal.new(0)
          Decimal.mult(qty, rate)
        else
          amount
        end
    end
  end

  defp parse_decimal(nil), do: nil
  defp parse_decimal(""), do: nil

  defp parse_decimal(value) when is_binary(value) do
    # Strip commas (thousand separators) before parsing
    cleaned = String.replace(value, ",", "")

    case Decimal.parse(cleaned) do
      {decimal, _} -> decimal
      :error -> nil
    end
  end

  defp parse_decimal(%Decimal{} = d), do: d
  defp parse_decimal(value) when is_integer(value), do: Decimal.new(value)
  defp parse_decimal(value) when is_float(value), do: Decimal.from_float(value)
  defp parse_decimal(_), do: nil

  defp has_content?(line) do
    present?(line["description"]) ||
      present?(line["rate"]) ||
      present?(line["item_id"])
  end

  defp present?(nil), do: false
  defp present?(""), do: false
  defp present?(_), do: true

  defp all_empty?(line_items) do
    Enum.all?(line_items, fn line -> !has_content?(line) end)
  end
end
