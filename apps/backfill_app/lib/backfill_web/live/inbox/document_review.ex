# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLive.DocumentReview do
  @moduledoc """
  Pure function components for document review UI in the inbox.

  Renders form variants for invoice (sales or supplier bill), quote, receipt, bank
  statement, and extraction-failed document types, plus a sticky footer with action buttons.
  """
  use Phoenix.Component

  import BackfillWeb.Components.AddressDisplay
  import BackfillWeb.CoreComponents, only: [icon: 1]

  alias Backfill.Vat.{Amounts, Lines}
  alias Backfill.DocumentExtractionEvidence
  alias Backfill.Inbox.DocumentDirection
  alias BackfillWeb.Components.LineItemsColumns
  alias BackfillWeb.Components.LineItemsEditor
  alias BackfillWeb.Components.LineItemsGrid
  alias BackfillWeb.Components.PartyCreatorPane
  alias BackfillWeb.Components.SearchableSelect
  alias BackfillWeb.Components.TransactionTotalsPanel
  alias BackfillWeb.Helpers.Formatting
  alias BackfillWeb.Live.Canonical.DocumentFormHelpers

  @default_line_visible_columns LineItemsColumns.default_visible(:invoice)

  # ============================================================================
  # Public Components
  # ============================================================================

  @doc """
  Dispatcher component — renders the correct form based on `metadata["document_type"]`.
  """
  attr(:task, :map, required: true)
  attr(:document_form, :map, default: %{})
  attr(:selected_transaction_ids, :any, default: MapSet.new())
  attr(:bank_accounts, :list, default: [])
  attr(:selected_bank_account_id, :string, default: nil)
  attr(:line_items, :list, default: [])
  attr(:customers, :list, default: [])
  attr(:items, :list, default: [])
  attr(:line_visible_columns, :list, default: @default_line_visible_columns)
  attr(:line_column_picker_open, :boolean, default: false)
  attr(:selected_customer, :any, default: nil)
  attr(:revenue_accounts, :list, default: [])
  attr(:expense_accounts, :list, default: [])
  attr(:tenant, :any, default: nil)
  attr(:qonto_match, :any, default: nil)
  attr(:transaction_link, :map, default: nil)

  def document_review_form(assigns) do
    metadata = assigns.task.metadata || %{}
    document_type = metadata["document_type"] || "unknown"
    historical_currency = assigns.document_form["currency"] || metadata["currency"]
    assigns = assign(assigns, :metadata, metadata)
    assigns = assign(assigns, :document_type, document_type)
    assigns = assign(assigns, :historical_currency, historical_currency)

    assigns =
      assign(
        assigns,
        :currency_options,
        DocumentFormHelpers.currency_options(assigns, historical_currency)
      )

    assigns
    |> assign(:direction, direction(assigns.task, assigns.tenant, assigns.document_form))
    |> assign(
      :read_again_failed?,
      metadata[DocumentExtractionEvidence.read_again_failed_key()] == true and
        metadata["extraction_failed"] != true
    )
    |> render_review()
  end

  defp render_review(assigns) do
    ~H"""
    <p
      :if={@read_again_failed?}
      id="doc-review-read-again-failed"
      class="mb-4 flex items-center gap-2 rounded-lg border border-warning/20 bg-warning/10 p-3 text-sm text-base-content"
    >
      <.icon name="hero-exclamation-triangle" class="size-4 shrink-0 text-warning" />
      The last reading failed. The previous values are kept; try again later or fill them in.
    </p>
    {render_form(assigns)}
    """
  end

  defp render_form(assigns) do
    case {assigns.document_type, assigns.direction} do
      {"invoice", :purchase} -> vendor_bill_form(assigns)
      {"invoice", :sale} -> invoice_form(assigns)
      {"quote", :sale} -> quote_form(assigns)
      {"quote", :purchase} -> received_quote_form(assigns)
      {"receipt", _} -> receipt_form(assigns)
      {"bank_statement", _} -> bank_statement_form(assigns)
      _ -> extraction_failed_form(assigns)
    end
  end

  @doc "Whether the reviewed invoice or quote is a sale or a purchase: the reviewer's choice, else inferred."
  def direction(task, tenant, document_form) do
    case (document_form || %{})["direction"] do
      "purchase" ->
        :purchase

      "sale" ->
        :sale

      _ when is_nil(tenant) ->
        :sale

      _ ->
        DocumentDirection.infer(task.metadata || %{}, %{
          name: tenant.name,
          legal_name: Map.get(tenant, :legal_name)
        })
    end
  end

  @doc """
  Footer actions for document review tasks — rendered in the detail pane footer slot.
  """
  attr(:task, :map, required: true)
  attr(:selected_transaction_ids, :any, default: MapSet.new())
  attr(:tenant, :any, default: nil)
  attr(:document_form, :map, default: %{})
  attr(:qonto_match, :any, default: nil)

  def footer_actions(assigns) do
    metadata = assigns.task.metadata || %{}
    document_type = metadata["document_type"] || "unknown"

    assigns =
      assigns
      |> assign(:document_type, document_type)
      |> assign(:direction, direction(assigns.task, assigns.tenant, assigns.document_form))

    ~H"""
    <div class="flex items-center justify-end gap-2">
      <button type="button" phx-click="dismiss" phx-value-id={@task.id} class="btn btn-ghost btn-sm">
        Dismiss
      </button>
      <%!-- Fork: read an extracted document again, its values kept until the reading succeeds. --%>
      <button
        :if={(@task.metadata || %{})["extraction_failed"] != true}
        type="button"
        id="doc-review-read-again"
        phx-click="retry_extraction"
        phx-value-id={@task.id}
        data-confirm="Read this document again? The new reading will replace the extracted values and your corrections."
        class="btn btn-ghost btn-sm"
      >
        <.icon name="hero-arrow-path" class="size-4" /> Read Again
      </button>
      <%= case @document_type do %>
        <% "invoice" -> %>
          <button type="submit" form="doc-review-form" class="btn btn-primary btn-sm">
            <.icon name="hero-check" class="size-4" />
            {invoice_submit_label(@direction, @qonto_match)}
          </button>
        <% "quote" -> %>
          <button :if={@direction == :sale} type="submit" form="doc-review-form" class="btn btn-primary btn-sm">
            <.icon name="hero-check" class="size-4" /> Create Quote
          </button>
        <% "receipt" -> %>
          <button type="submit" form="doc-review-form" class="btn btn-primary btn-sm">
            <.icon name="hero-check" class="size-4" />
            {receipt_submit_label(@document_form, @qonto_match)}
          </button>
        <% "bank_statement" -> %>
          <button type="submit" form="doc-review-form" class="btn btn-primary btn-sm">
            <.icon name="hero-check" class="size-4" />
            Import {MapSet.size(@selected_transaction_ids)} Selected
          </button>
        <% _ -> %>
          <%= if (@task.metadata || %{})["extraction_failed"] do %>
            <button phx-click="retry_extraction" phx-value-id={@task.id} class="btn btn-primary btn-sm">
              <.icon name="hero-arrow-path" class="size-4" /> Retry Extraction
            </button>
          <% else %>
            <button phx-click="resolve" phx-value-id={@task.id} class="btn btn-success btn-sm btn-outline">
              <.icon name="hero-check" class="size-4" /> Resolve
            </button>
          <% end %>
      <% end %>
    </div>
    """
  end

  @doc """
  Confidence badge component.
  """
  attr(:confidence, :string, default: nil)

  def confidence_badge(assigns) do
    ~H"""
    <%= if @confidence do %>
      <span class={[
        "px-2 py-0.5 text-xs font-medium rounded-full",
        @confidence == "high" && "bg-success/20 text-success",
        @confidence == "medium" && "bg-warning/20 text-warning",
        @confidence == "low" && "bg-error/20 text-error"
      ]}>
        {@confidence} confidence
      </span>
    <% end %>
    """
  end

  # ============================================================================
  # Form Variants
  # ============================================================================

  defp invoice_form(assigns) do
    # line_items are already normalized in init_document_state and kept
    # in sync by handle_form_change — don't re-normalize here or we
    # lose item_id selections.

    terms_value =
      assigns.document_form["terms"] ||
        normalize_terms(assigns.metadata["terms"])

    # With no extracted currency the select submits its first option, so the
    # totals are formatted in that currency too.
    totals_currency =
      assigns.historical_currency ||
        case assigns.currency_options do
          [{_label, code} | _rest] -> code
          [] -> nil
        end

    # Approval saves the lines total, so flag an extracted document total
    # (e.g. one including tax) that the reviewed lines don't add up to.
    lines_total = LineItemsEditor.calculate_total(assigns.line_items)

    extracted_total_mismatch =
      case Decimal.cast(assigns.metadata["total_amount"]) do
        {:ok, extracted_total} ->
          if Decimal.eq?(extracted_total, lines_total),
            do: nil,
            else: %{extracted: extracted_total, lines: lines_total}

        :error ->
          nil
      end

    assigns =
      assigns
      |> assign(:terms_value, terms_value)
      |> assign(:totals_currency, totals_currency)
      |> assign(:extracted_total_mismatch, extracted_total_mismatch)

    ~H"""
    <div class="space-y-5">
      <div class="flex items-center gap-2">
        <.icon name="hero-document-magnifying-glass" class="size-5 text-teal-600" />
        <h3 class="text-sm font-semibold text-base-content">Invoice Extraction</h3>
        <.confidence_badge confidence={@metadata["confidence"]} />
        <span class="text-xs text-base-content/40 ml-auto">{@metadata["filename"]}</span>
      </div>

      <form id="doc-review-form" phx-submit="approve_document" phx-change="document_form_change" class="space-y-5">
        <input type="hidden" name="action" value="create_invoice" />
        <input type="hidden" name="task_id" value={@task.id} />
        <.direction_selector direction={@direction} />

        <%!-- Customer Card --%>
        <div class="bg-base-100 rounded-lg border border-neutral p-4">
          <h4 class="text-xs font-semibold text-base-content/60 uppercase tracking-wide mb-3">Customer</h4>
          <div class="mb-3">
            <.live_component
              module={SearchableSelect}
              id="doc-review-customer-select"
              name="customer_id"
              value={@document_form["customer_id"]}
              options={Enum.map(@customers, fn c ->
                %{id: c.id, name: c.name, secondary: c.company_name || c.email}
              end)}
              placeholder="Search customers..."
              on_select="customer_selected"
              add_new_label="Add new customer"
              add_new_event="open_party_creator"
              add_new_payload={%{
                party_type: :customer,
                target: :inbox_document_customer,
                component_id: PartyCreatorPane.component_id()
              }}
            />
          </div>

          <%!-- Bill To Address Preview --%>
          <%= if @selected_customer do %>
            <div class="bg-base-200/50 rounded-lg p-3">
              <h5 class="text-xs font-medium text-base-content/60 uppercase tracking-wider mb-1">Bill To</h5>
              <div class="text-sm space-y-0.5">
                <p class="font-medium">{@selected_customer.name}</p>
                <%= if @selected_customer.company_name do %>
                  <p>{@selected_customer.company_name}</p>
                <% end %>
                <.address_display address={Backfill.Addresses.CalculatorInput.default_billing(@selected_customer)} />
                <%= if @selected_customer.email do %>
                  <p class="text-base-content/60">{@selected_customer.email}</p>
                <% end %>
              </div>
            </div>
          <% else %>
            <%!-- Fallback: show extracted name if no customer selected --%>
            <%= if extracted = (@metadata["customer_name"] || @metadata["vendor_name"]) do %>
              <p class="text-sm text-base-content/50">
                Extracted: <span class="font-medium text-base-content/70">{extracted}</span>
              </p>
            <% end %>
          <% end %>
        </div>

        <%!-- Invoice Details Card --%>
        <div class="bg-base-100 rounded-lg border border-neutral p-4">
          <h4 class="text-xs font-semibold text-base-content/60 uppercase tracking-wide mb-3">Invoice Details</h4>
          <div class="grid grid-cols-3 gap-4">
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Invoice #</label>
              <input
                type="text"
                name="invoice_number"
                value={@document_form["invoice_number"] || @metadata["invoice_number"]}
                class="input input-bordered input-sm w-full"
              />
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Invoice Date</label>
              <input
                type="date"
                name="invoice_date"
                value={@document_form["invoice_date"] || @metadata["invoice_date"]}
                class="input input-bordered input-sm w-full"
              />
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Due Date</label>
              <input
                type="date"
                name="due_date"
                value={@document_form["due_date"] || @metadata["due_date"]}
                class="input input-bordered input-sm w-full"
              />
            </div>
          </div>
          <div class="grid grid-cols-3 gap-4 mt-4">
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Terms</label>
              <select name="terms" class="select select-bordered select-sm w-full">
                <option value="">—</option>
                <option value="due_on_receipt" selected={@terms_value == "due_on_receipt"}>Due on Receipt</option>
                <option value="net_15" selected={@terms_value == "net_15"}>Net 15</option>
                <option value="net_30" selected={@terms_value == "net_30"}>Net 30</option>
                <option value="net_60" selected={@terms_value == "net_60"}>Net 60</option>
              </select>
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Currency</label>
              <select name="currency" class="select select-bordered select-sm w-full">
                <%= for {label, code} <- @currency_options do %>
                  <option value={code} selected={@historical_currency == code}>
                    {label}
                  </option>
                <% end %>
              </select>
            </div>
            <div></div>
          </div>
        </div>

        <%!-- Line Items --%>
        <LineItemsGrid.grid
          id="inbox-document-review-line-items-grid"
          line_items={@line_items}
          columns={LineItemsColumns.invoice_columns(items: @items)}
          visible_columns={@line_visible_columns}
          currency={@historical_currency}
          field_prefix="lines"
          picker_open={@line_column_picker_open}
          toggle_column_event="toggle_line_column"
          toggle_column_picker_event="toggle_line_column_picker"
          close_column_picker_event="close_line_column_picker"
        />

        <%!-- Totals --%>
        <TransactionTotalsPanel.transaction_totals_panel
          id="inbox-document-review-totals-panel"
          title="Draft totals"
          variant={:form}
          currency={@totals_currency}
          line_items={@line_items}
        />
        <p
          :if={@extracted_total_mismatch}
          id="inbox-document-review-total-mismatch"
          class="flex items-start gap-1.5 text-xs text-warning"
        >
          <.icon name="hero-exclamation-triangle" class="size-4 shrink-0" />
          <span>
            The document total is {Formatting.format_currency(@extracted_total_mismatch.extracted, @totals_currency)},
            but the lines add up to {Formatting.format_currency(@extracted_total_mismatch.lines, @totals_currency)}.
            The invoice is created for the lines total, so add or adjust lines to match.
          </span>
        </p>

        <%!-- Notes Card --%>
        <div class="bg-base-100 rounded-lg border border-neutral p-4">
          <h4 class="text-xs font-semibold text-base-content/60 uppercase tracking-wide mb-3">Notes</h4>
          <textarea
            name="notes"
            rows="2"
            class="textarea textarea-bordered textarea-sm w-full"
            placeholder="Additional notes..."
          >{@document_form["notes"] || @metadata["notes"] || ""}</textarea>
        </div>

        <.source_attachment metadata={@metadata} record_label="invoice" />
      </form>
    </div>
    """
  end

  attr(:direction, :atom, required: true)

  defp direction_selector(assigns) do
    ~H"""
    <div id="doc-review-direction" class="flex items-center gap-4 text-sm" role="radiogroup" aria-label="Document direction">
      <label class="flex items-center gap-2 cursor-pointer">
        <input type="radio" id="doc-review-direction-sale" name="direction" value="sale" class="radio radio-sm" checked={@direction == :sale} />
        Sales invoice
      </label>
      <label class="flex items-center gap-2 cursor-pointer">
        <input type="radio" id="doc-review-direction-purchase" name="direction" value="purchase" class="radio radio-sm" checked={@direction == :purchase} />
        Supplier bill
      </label>
    </div>
    """
  end

  attr(:expense_accounts, :list, required: true)
  attr(:selected, :any, default: nil)

  defp expense_account_field(assigns) do
    ~H"""
    <div class="col-span-2">
      <label for="doc-review-expense-account" class="block text-sm font-medium text-base-content mb-1">Expense Account</label>
      <%= if @expense_accounts == [] do %>
        <p id="doc-review-no-expense-account" class="text-sm text-warning">
          This company has no expense account yet. Add one in your chart of accounts, then come back to this bill.
        </p>
      <% else %>
        <select id="doc-review-expense-account" name="expense_account_id" class="select select-bordered select-sm w-full">
          <%= for account <- @expense_accounts do %>
            <option value={account.id} selected={@selected == account.id}>
              {account_label(account)}
            </option>
          <% end %>
        </select>
      <% end %>
    </div>
    """
  end

  defp selected_expense_account(assigns) do
    assigns.document_form["expense_account_id"] ||
      Enum.find_value(assigns.expense_accounts, &(Map.get(&1, :slot) == "expense" && &1.id))
  end

  @doc "Fork: the VAT fields of a purchase form, the reviewer's edits over the extraction."
  def vat_form(metadata, document_form, total_key) do
    metadata = metadata || %{}
    document_form = document_form || %{}

    pick = fn key -> to_text(document_form[key] || metadata[key]) end

    form = %{
      "total_amount" => pick.(total_key),
      "subtotal" => pick.("subtotal"),
      "tax_amount" => pick.("tax_amount"),
      "vat_rates" => document_form["vat_rates"] || extracted_rates(metadata),
      "vat_mention" => pick.("vat_mention") || "none",
      "vat_allocation" => document_form["vat_allocation"] || "shared"
    }

    amounts = Amounts.from_form(form, "invoice")

    to_check? =
      amounts.mention == "none" and not Lines.coherent?(amounts, "EUR")

    Map.put(form, "to_check", to_check?)
  end

  defp extracted_rates(metadata) do
    metadata
    |> Map.get("tax_breakdown")
    |> List.wrap()
    |> Enum.filter(&is_map/1)
    |> Enum.with_index()
    |> Map.new(fn {rate, i} -> {Integer.to_string(i), stringify_rate(rate)} end)
  end

  defp stringify_rate(rate), do: Map.new(rate, fn {key, value} -> {key, to_string(value)} end)

  defp to_text(nil), do: nil
  defp to_text(value), do: to_string(value)

  attr(:form, :map, required: true)
  attr(:allocation, :boolean, default: true)

  defp vat_fields(assigns) do
    assigns =
      assign(
        assigns,
        :rates,
        Enum.sort_by(assigns.form["vat_rates"] || %{}, fn {i, _} -> String.to_integer(i) end)
      )

    ~H"""
    <div id="doc-review-vat" class="mt-4 border-t border-neutral pt-4 space-y-3">
      <div class="flex items-center gap-2">
        <h4 class="text-sm font-medium text-base-content">VAT</h4>
        <span :if={@form["to_check"]} id="doc-review-vat-to-check" class="badge badge-warning badge-sm">
          VAT to check
        </span>
      </div>
      <div class="grid grid-cols-2 gap-4">
        <div>
          <label for="doc-review-subtotal" class="block text-sm font-medium text-base-content mb-1">Amount before tax</label>
          <input type="number" step="0.01" id="doc-review-subtotal" name="subtotal" value={@form["subtotal"]} class="input input-bordered input-sm w-full" />
        </div>
        <div>
          <label for="doc-review-tax-amount" class="block text-sm font-medium text-base-content mb-1">VAT</label>
          <input type="number" step="0.01" id="doc-review-tax-amount" name="tax_amount" value={@form["tax_amount"]} class="input input-bordered input-sm w-full" />
        </div>
      </div>
      <%= for {index, rate} <- @rates do %>
        <div id={"doc-review-vat-rate-#{index}"} class="grid grid-cols-[1fr_1fr_1fr_auto] gap-2 items-end">
          <div>
            <label class="block text-xs text-base-content/60 mb-1">Rate %</label>
            <input type="number" step="0.1" name={"vat_rates[#{index}][rate]"} value={rate["rate"]} class="input input-bordered input-sm w-full" />
          </div>
          <div>
            <label class="block text-xs text-base-content/60 mb-1">Before tax</label>
            <input type="number" step="0.01" name={"vat_rates[#{index}][taxable_amount]"} value={rate["taxable_amount"]} class="input input-bordered input-sm w-full" />
          </div>
          <div>
            <label class="block text-xs text-base-content/60 mb-1">VAT</label>
            <input type="number" step="0.01" name={"vat_rates[#{index}][tax_amount]"} value={rate["tax_amount"]} class="input input-bordered input-sm w-full" />
          </div>
          <button type="button" id={"doc-review-remove-vat-rate-#{index}"} phx-click="remove_vat_rate" phx-value-index={index} class="btn btn-ghost btn-sm" aria-label="Remove this VAT rate">
            <.icon name="hero-x-mark" class="size-4" />
          </button>
        </div>
      <% end %>
      <button type="button" id="doc-review-add-vat-rate" phx-click="add_vat_rate" class="btn btn-ghost btn-xs">
        <.icon name="hero-plus" class="size-3" /> Add VAT rate
      </button>
      <div class="grid grid-cols-2 gap-4">
        <div>
          <label for="doc-review-vat-mention" class="block text-sm font-medium text-base-content mb-1">VAT mention</label>
          <select id="doc-review-vat-mention" name="vat_mention" class="select select-bordered select-sm w-full">
            <option value="none" selected={@form["vat_mention"] == "none"}>None</option>
            <option value="reverse_charge" selected={@form["vat_mention"] == "reverse_charge"}>Reverse charge</option>
            <option value="not_applicable_293b" selected={@form["vat_mention"] == "not_applicable_293b"}>VAT not applicable (art. 293 B)</option>
            <option value="exempt" selected={@form["vat_mention"] == "exempt"}>Exempt</option>
          </select>
        </div>
        <div :if={@allocation}>
          <label for="doc-review-vat-allocation" class="block text-sm font-medium text-base-content mb-1">VAT allocation</label>
          <select id="doc-review-vat-allocation" name="vat_allocation" class="select select-bordered select-sm w-full">
            <option value="shared" selected={@form["vat_allocation"] == "shared"}>Shared activity</option>
            <option value="taxed" selected={@form["vat_allocation"] == "taxed"}>Taxed activity</option>
            <option value="exempt" selected={@form["vat_allocation"] == "exempt"}>Exempt activity</option>
          </select>
        </div>
      </div>
    </div>
    """
  end

  # Fork: a receipt is a paid supplier invoice; it can be recorded as a supplier bill instead.
  def receipt_as(document_form),
    do:
      if((document_form || %{})["receipt_as"] == "vendor_bill", do: :vendor_bill, else: :expense)

  defp vendor_bill_form(assigns) do
    assigns = assign(assigns, :selected_expense_account, selected_expense_account(assigns))

    ~H"""
    <div class="space-y-5">
      <div class="flex items-center gap-2">
        <.icon name="hero-document-magnifying-glass" class="size-5 text-teal-600" />
        <h3 class="text-sm font-semibold text-base-content">Supplier Bill Extraction</h3>
        <.confidence_badge confidence={@metadata["confidence"]} />
        <span class="text-xs text-base-content/40 ml-auto">{@metadata["filename"]}</span>
      </div>

      <form id="doc-review-form" phx-submit="approve_document" phx-change="document_form_change" class="space-y-5">
        <input type="hidden" name="action" value="create_vendor_bill" />
        <input type="hidden" name="task_id" value={@task.id} />
        <.direction_selector direction={@direction} />
        <.qonto_banner :if={@qonto_match} qonto_match={@qonto_match} />
        <.transaction_link :if={@transaction_link} link={@transaction_link} task={@task} />

        <div class="bg-base-100 rounded-lg border border-neutral p-4">
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label for="doc-review-vendor-name" class="block text-sm font-medium text-base-content mb-1">Vendor</label>
              <input type="text" id="doc-review-vendor-name" name="vendor_name"
                value={@document_form["vendor_name"] || @metadata["vendor_name"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-bill-number" class="block text-sm font-medium text-base-content mb-1">Bill #</label>
              <input type="text" id="doc-review-bill-number" name="invoice_number"
                value={@document_form["invoice_number"] || @metadata["invoice_number"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-bill-date" class="block text-sm font-medium text-base-content mb-1">Bill Date</label>
              <input type="date" id="doc-review-bill-date" name="invoice_date"
                value={@document_form["invoice_date"] || @metadata["invoice_date"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-due-date" class="block text-sm font-medium text-base-content mb-1">Due Date</label>
              <input type="date" id="doc-review-due-date" name="due_date"
                value={@document_form["due_date"] || @metadata["due_date"] || @metadata["invoice_date"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-total" class="block text-sm font-medium text-base-content mb-1">Total Amount</label>
              <input type="number" step="0.01" id="doc-review-total" name="total_amount"
                value={@document_form["total_amount"] || @metadata["total_amount"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-currency" class="block text-sm font-medium text-base-content mb-1">Currency</label>
              <select id="doc-review-currency" name="currency" class="select select-bordered select-sm w-full">
                <%= for {label, code} <- @currency_options do %>
                  <option value={code} selected={@historical_currency == code}>{label}</option>
                <% end %>
              </select>
            </div>
            <.expense_account_field
              :if={not attachment_only_qonto?(@qonto_match)}
              expense_accounts={@expense_accounts}
              selected={@selected_expense_account}
            />
          </div>
          <.vat_fields form={vat_form(@metadata, @document_form, "total_amount")} />
        </div>

        <.source_attachment
          metadata={@metadata}
          record_label="supplier bill"
          qonto_match={@qonto_match}
        />
      </form>
    </div>
    """
  end

  defp quote_form(assigns) do
    ~H"""
    <div class="space-y-5">
      <div class="flex items-center gap-2">
        <.icon name="hero-document-magnifying-glass" class="size-5 text-teal-600" />
        <h3 class="text-sm font-semibold text-base-content">Quote Extraction</h3>
        <.confidence_badge confidence={@metadata["confidence"]} />
        <span class="text-xs text-base-content/40 ml-auto">{@metadata["filename"]}</span>
      </div>

      <form id="doc-review-form" phx-submit="approve_document" phx-change="document_form_change" class="space-y-5">
        <input type="hidden" name="action" value="create_quote" />
        <input type="hidden" name="task_id" value={@task.id} />

        <div class="bg-base-100 rounded-lg border border-neutral p-4">
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label for="doc-review-customer-name" class="block text-sm font-medium text-base-content mb-1">Customer</label>
              <input type="text" id="doc-review-customer-name" name="customer_name"
                value={@document_form["customer_name"] || @metadata["customer_name"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-quote-number" class="block text-sm font-medium text-base-content mb-1">Quote #</label>
              <input type="text" id="doc-review-quote-number" name="quote_number"
                value={@document_form["quote_number"] || @metadata["quote_number"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-issued-at" class="block text-sm font-medium text-base-content mb-1">Quote Date</label>
              <input type="date" id="doc-review-issued-at" name="quote_date"
                value={@document_form["quote_date"] || @metadata["quote_date"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-expires-at" class="block text-sm font-medium text-base-content mb-1">Expires</label>
              <input type="date" id="doc-review-expires-at" name="expiry_date"
                value={@document_form["expiry_date"] || @metadata["expiry_date"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-quote-total" class="block text-sm font-medium text-base-content mb-1">Total Amount</label>
              <input type="number" step="0.01" id="doc-review-quote-total" name="total_amount"
                value={@document_form["total_amount"] || @metadata["total_amount"]}
                class="input input-bordered input-sm w-full" />
            </div>
            <div>
              <label for="doc-review-quote-currency" class="block text-sm font-medium text-base-content mb-1">Currency</label>
              <select id="doc-review-quote-currency" name="currency" class="select select-bordered select-sm w-full">
                <%= for {label, code} <- @currency_options do %>
                  <option value={code} selected={@historical_currency == code}>{label}</option>
                <% end %>
              </select>
            </div>
          </div>
        </div>

        <.source_attachment metadata={@metadata} record_label="quote" />
      </form>
    </div>
    """
  end

  defp received_quote_form(assigns) do
    ~H"""
    <div class="space-y-4">
      <div class="flex items-center gap-2">
        <.icon name="hero-document-text" class="size-5 text-teal-600" />
        <h3 class="text-sm font-semibold text-base-content">Received quote — kept as a document</h3>
      </div>
      <p class="text-sm text-base-content/70">
        {@metadata["vendor_name"] || "A supplier"} sent this quote. Backfill only records quotes the company issues;
        dismiss this task once you have read it.
      </p>
    </div>
    """
  end

  defp invoice_submit_label(:sale, _qonto_match), do: "Create Invoice"
  defp invoice_submit_label(:purchase, %{action: :attach_expense}), do: "Attach to Expense"
  defp invoice_submit_label(:purchase, %{action: :attach_bill}), do: "Attach to Bill"

  defp invoice_submit_label(:purchase, %{action: :vat_switch}),
    do: "Replace Expense with Bill (VAT)"

  defp invoice_submit_label(:purchase, %{action: :link_pending}),
    do: "Create Bill & Match Payment"

  defp invoice_submit_label(:purchase, _qonto_match), do: "Create Bill"

  defp receipt_submit_label(_document_form, %{action: :attach_expense}), do: "Attach to Expense"
  defp receipt_submit_label(_document_form, %{action: :attach_bill}), do: "Attach to Bill"

  defp receipt_submit_label(_document_form, %{action: :vat_switch}),
    do: "Replace Expense with Bill (VAT)"

  defp receipt_submit_label(document_form, %{action: :link_pending}) do
    if receipt_as(document_form) == :vendor_bill,
      do: "Create Bill & Match Payment",
      else: "Create Expense"
  end

  defp receipt_submit_label(document_form, _qonto_match) do
    if receipt_as(document_form) == :vendor_bill,
      do: "Create Supplier Bill",
      else: "Create Expense"
  end

  defp attachment_only_qonto?(%{action: action}) when action in [:attach_expense, :attach_bill],
    do: true

  defp attachment_only_qonto?(_qonto_match), do: false

  attr(:qonto_match, :map, required: true)

  defp qonto_banner(assigns) do
    txn = assigns.qonto_match.transaction
    warning? = assigns.qonto_match.action == :vat_deduction_unset

    assigns =
      assigns
      |> assign(:txn, txn)
      |> assign(:warning?, warning?)
      |> assign(:summary, qonto_action_summary(assigns.qonto_match.action))

    ~H"""
    <div
      id="doc-review-qonto-banner"
      class={[
        "rounded-lg border p-3 text-sm space-y-1",
        @warning? && "border-warning/40 bg-warning/10 text-base-content",
        not @warning? && "border-info/30 bg-info/10 text-base-content"
      ]}
    >
      <div class="flex items-center gap-2 font-medium">
        <.icon
          name={if @warning?, do: "hero-exclamation-triangle", else: "hero-link"}
          class={if @warning?, do: "size-4 shrink-0 text-warning", else: "size-4 shrink-0 text-info"}
        />
        <span>
          Linked Qonto transaction: {transaction_summary(@txn)}
        </span>
      </div>
      <p class="text-xs text-base-content/75 pl-6">{@summary}</p>
    </div>
    """
  end

  attr(:link, :map, required: true)
  attr(:task, :map, required: true)

  defp transaction_link(%{task: %{status: status}} = assigns)
       when status in [:open, :in_progress, :snoozed] do
    ~H"""
    <p
      :if={@link.mismatch}
      id="doc-review-transaction-mismatch"
      class="flex items-start gap-2 rounded-lg border border-warning/40 bg-warning/10 p-3 text-sm text-base-content"
    >
      <.icon name="hero-exclamation-triangle" class="size-4 mt-0.5 shrink-0 text-warning" />
      <span>
        Linked to {transaction_summary(@link.mismatch)}, but the amount or currency differs from this
        document. Approving will not reconcile them: correct the total if it was misread.
      </span>
    </p>
    <section
      :if={@link.candidates != []}
      id="doc-review-transaction-candidates"
      class="rounded-lg border border-info/30 bg-info/10 p-3 text-sm space-y-2"
    >
      <h4 class="font-medium">Possible transactions</h4>
      <div :for={txn <- @link.candidates} class="flex items-center justify-between gap-3">
        <span>{transaction_summary(txn)}</span>
        <button
          type="button"
          id={"link-transaction-#{txn.id}"}
          phx-click="link_transaction"
          phx-value-id={txn.id}
          class="btn btn-sm btn-ghost"
          aria-label={"Link to #{transaction_summary(txn)}"}
        >
          Link
        </button>
      </div>
    </section>
    <button
      :if={@link.by_hand?}
      type="button"
      id="unlink-transaction"
      phx-click="unlink_transaction"
      class="btn btn-ghost btn-xs"
    >
      Unlink transaction
    </button>
    """
  end

  defp transaction_link(assigns), do: ~H""

  defp transaction_summary(txn) do
    "#{txn.description || txn.merchant_name || "Outflow"} " <>
      "(#{Formatting.format_currency(Decimal.abs(txn.amount), txn.currency)} · " <>
      "#{Formatting.format_date(txn.posted_at)} · #{txn.status})"
  end

  defp qonto_action_summary(:attach_expense) do
    "This file will be attached as a receipt to the existing expense. " <>
      "No new charge or ledger entry will be created."
  end

  defp qonto_action_summary(:vat_switch) do
    "Approving will unpost the bank expense, create and post a supplier bill " <>
      "with deductible VAT (44566), and record the bill payment."
  end

  defp qonto_action_summary(:vat_deduction_unset) do
    "This purchase carries VAT. Choose whether this company deducts VAT " <>
      "in Settings > Accounting before approving."
  end

  defp qonto_action_summary(:attach_bill) do
    "This file will be attached to the existing supplier bill without creating a duplicate."
  end

  defp qonto_action_summary(:link_pending) do
    "Approving will create a draft supplier bill and link this pending Qonto transaction " <>
      "as its bill payment."
  end

  defp account_label(account) do
    case Map.get(account, :code) do
      code when code in [nil, ""] -> account.name
      code -> "#{code} · #{account.name}"
    end
  end

  defp receipt_form(assigns) do
    assigns =
      assigns
      |> assign(:receipt_as, receipt_as(assigns.document_form))
      |> assign(:selected_expense_account, selected_expense_account(assigns))

    ~H"""
    <div class="space-y-6">
      <div class="flex items-center gap-2 mb-2">
        <.icon name="hero-document-magnifying-glass" class="size-5 text-teal-600" />
        <h3 class="text-sm font-semibold text-base-content">Receipt / Expense Extraction</h3>
        <.confidence_badge confidence={@metadata["confidence"]} />
      </div>

      <div class="text-xs text-base-content/50 mb-3">
        Source: {@metadata["filename"]}
      </div>

      <form id="doc-review-form" phx-submit="approve_document" phx-change="document_form_change" class="space-y-4">
        <input :if={@receipt_as == :expense} type="hidden" name="action" value="create_expense" />
        <input :if={@receipt_as == :vendor_bill} type="hidden" name="action" value="create_receipt_bill" />
        <input type="hidden" name="task_id" value={@task.id} />

        <div id="doc-review-receipt-as" class="flex items-center gap-4 text-sm" role="radiogroup" aria-label="Record the receipt as">
          <label class="flex items-center gap-2 cursor-pointer">
            <input type="radio" id="doc-review-receipt-as-expense" name="receipt_as" value="expense" class="radio radio-sm" checked={@receipt_as == :expense} />
            Expense
          </label>
          <label class="flex items-center gap-2 cursor-pointer">
            <input type="radio" id="doc-review-receipt-as-vendor-bill" name="receipt_as" value="vendor_bill" class="radio radio-sm" checked={@receipt_as == :vendor_bill} />
            Supplier bill (paid, invoice to come)
          </label>
        </div>

        <.qonto_banner
          :if={@qonto_match && not (@qonto_match.action == :link_pending && @receipt_as == :expense)}
          qonto_match={@qonto_match}
        />
        <.transaction_link :if={@transaction_link} link={@transaction_link} task={@task} />

        <div class="grid grid-cols-2 gap-4">
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Merchant Name</label>
            <input
              type="text"
              name="merchant_name"
              value={@document_form["merchant_name"] || @metadata["merchant_name"]}
              class="input input-bordered input-sm w-full"
            />
          </div>
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Date</label>
            <input
              type="date"
              name="receipt_date"
              value={@document_form["receipt_date"] || @metadata["receipt_date"]}
              class="input input-bordered input-sm w-full"
            />
          </div>
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Total Amount</label>
            <input
              type="number"
              step="0.01"
              name="receipt_total"
              value={@document_form["receipt_total"] || @metadata["receipt_total"]}
              class="input input-bordered input-sm w-full"
            />
          </div>
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Category</label>
            <input
              type="text"
              name="category"
              value={@document_form["category"] || @metadata["category"]}
              placeholder="e.g., Office Supplies"
              class="input input-bordered input-sm w-full"
            />
          </div>
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Payment Method</label>
            <input
              type="text"
              name="payment_method"
              value={@document_form["payment_method"] || @metadata["payment_method"]}
              class="input input-bordered input-sm w-full"
            />
          </div>
          <.expense_account_field
            :if={
              (@receipt_as == :vendor_bill or match?(%{action: :vat_switch}, @qonto_match)) and
                not attachment_only_qonto?(@qonto_match)
            }
            expense_accounts={@expense_accounts}
            selected={@selected_expense_account}
          />
        </div>
        <.vat_fields
          form={vat_form(@metadata, @document_form, "receipt_total")}
          allocation={@receipt_as == :vendor_bill or match?(%{action: :vat_switch}, @qonto_match)}
        />

        <.source_attachment
          metadata={@metadata}
          record_label={if @receipt_as == :vendor_bill, do: "supplier bill", else: "expense"}
          qonto_match={@qonto_match}
        />
      </form>
    </div>
    """
  end

  defp bank_statement_form(assigns) do
    transactions = assigns.metadata["transactions"] || []
    assigns = assign(assigns, :transactions, transactions)

    ~H"""
    <div class="space-y-6">
      <div class="flex items-center gap-2 mb-2">
        <.icon name="hero-document-magnifying-glass" class="size-5 text-teal-600" />
        <h3 class="text-sm font-semibold text-base-content">Bank Statement Extraction</h3>
        <.confidence_badge confidence={@metadata["confidence"]} />
      </div>

      <div class="text-xs text-base-content/50 mb-3">
        Source: {@metadata["filename"]}
      </div>

      <%!-- Statement Info --%>
      <div class="bg-base-200/50 rounded-lg p-4">
        <div class="grid grid-cols-2 gap-4 text-sm">
          <div>
            <span class="text-base-content/50">Account</span>
            <p class="font-medium">{@metadata["account_name"] || "—"}</p>
          </div>
          <div>
            <span class="text-base-content/50">Period</span>
            <p>{@metadata["statement_period_start"]} to {@metadata["statement_period_end"]}</p>
          </div>
          <div>
            <span class="text-base-content/50">Beginning Balance</span>
            <p class="font-mono">{format_amount(@metadata["beginning_balance"])}</p>
          </div>
          <div>
            <span class="text-base-content/50">Ending Balance</span>
            <p class="font-mono">{format_amount(@metadata["ending_balance"])}</p>
          </div>
        </div>
      </div>

      <form id="doc-review-form" phx-submit="approve_document" phx-change="document_form_change">
        <input type="hidden" name="action" value="import_transactions" />
        <input type="hidden" name="task_id" value={@task.id} />

        <%!-- Bank Account Selection --%>
        <div class="mb-4">
          <label class="block text-sm font-medium text-base-content mb-1">Map to Bank Account</label>
          <select name="bank_account_id" class="select select-bordered select-sm w-full">
            <option value="">Select a bank account...</option>
            <%= for acct <- @bank_accounts do %>
              <option
                value={acct.id}
                selected={@selected_bank_account_id == acct.id}
              >
                {acct.name} ({acct.institution_name})
              </option>
            <% end %>
          </select>
        </div>

        <%!-- Transactions Table --%>
        <%= if length(@transactions) > 0 do %>
          <div>
            <div class="flex items-center justify-between mb-2">
              <h4 class="text-sm font-medium text-base-content">{length(@transactions)} Transactions</h4>
              <div class="flex gap-2">
                <button type="button" phx-click="select_all_stmt_txns" class="btn btn-xs btn-ghost">
                  Select All
                </button>
                <button type="button" phx-click="deselect_all_stmt_txns" class="btn btn-xs btn-ghost">
                  Deselect All
                </button>
              </div>
            </div>
            <div class="overflow-x-auto max-h-64 overflow-y-auto">
              <table class="table table-xs">
                <thead class="sticky top-0 bg-base-100">
                  <tr class="text-base-content/50">
                    <th class="w-8"></th>
                    <th>Date</th>
                    <th>Description</th>
                    <th class="text-right">Amount</th>
                    <th>Type</th>
                  </tr>
                </thead>
                <tbody>
                  <%= for {txn, idx} <- Enum.with_index(@transactions) do %>
                    <tr class={[MapSet.member?(@selected_transaction_ids, idx) && "bg-primary/5"]}>
                      <td>
                        <input
                          type="checkbox"
                          name={"selected_txns[#{idx}]"}
                          value="true"
                          checked={MapSet.member?(@selected_transaction_ids, idx)}
                          phx-click="toggle_stmt_txn"
                          phx-value-idx={idx}
                          class="checkbox checkbox-xs"
                        />
                      </td>
                      <td class="text-sm">{txn["date"]}</td>
                      <td class="text-sm max-w-48 truncate">{txn["description"]}</td>
                      <td class={["text-right text-sm font-mono",
                        txn["type"] == "credit" && "text-success",
                        txn["type"] == "debit" && "text-error"
                      ]}>
                        {format_amount(txn["amount"])}
                      </td>
                      <td class="text-xs text-base-content/60">{txn["type"]}</td>
                    </tr>
                  <% end %>
                </tbody>
              </table>
            </div>
          </div>
        <% end %>
      </form>
    </div>
    """
  end

  # Approval attaches the reviewed upload to the created or matched record
  # (`Backfill.Inbox.DocumentApproval`); this card tells the reviewer so.
  attr(:metadata, :map, required: true)
  attr(:record_label, :string, required: true)
  attr(:qonto_match, :map, default: nil)

  defp source_attachment(assigns) do
    byte_size =
      get_in(assigns.metadata, [DocumentExtractionEvidence.metadata_key(), "file", "byte_size"])

    assigns =
      assigns
      |> assign(:size_mb, if(is_integer(byte_size), do: Float.round(byte_size / 1_000_000, 2)))
      |> assign(:target_label, attachment_target_label(assigns.qonto_match, assigns.record_label))

    ~H"""
    <div id="doc-review-source-attachment" class="bg-base-100 rounded-lg border border-neutral p-4">
      <h4 class="text-xs font-semibold text-base-content/60 uppercase tracking-wide mb-3">Attachment</h4>
      <div class="flex items-center gap-3 p-3 bg-base-200/50 rounded-lg">
        <.icon name="hero-document" class="size-5 shrink-0 text-base-content/60" />
        <span class="text-sm flex-1 truncate">{@metadata["filename"] || "Uploaded document"}</span>
        <span :if={@size_mb} class="text-xs text-base-content/40">{@size_mb} MB</span>
      </div>
      <p :if={@target_label} class="mt-2 flex items-center gap-1.5 text-xs text-base-content/60">
        <.icon name="hero-paper-clip" class="size-3.5 shrink-0" />
        This file will be attached to the {@target_label}.
      </p>
    </div>
    """
  end

  defp attachment_target_label(%{action: :attach_expense}, _record_label),
    do: "existing expense"

  defp attachment_target_label(%{action: :attach_bill}, _record_label),
    do: "existing supplier bill"

  defp attachment_target_label(%{action: :vat_switch}, _record_label),
    do: "new supplier bill"

  defp attachment_target_label(%{action: :vat_deduction_unset}, _record_label),
    do: nil

  defp attachment_target_label(_qonto_match, record_label),
    do: "new #{record_label}"

  defp extraction_failed_form(assigns) do
    ~H"""
    <div class="space-y-6">
      <%= if @metadata["extraction_failed"] do %>
        <div class="bg-error/5 border border-error/20 rounded-lg p-4">
          <div class="flex items-center gap-2 mb-2">
            <.icon name="hero-exclamation-triangle" class="size-5 text-error" />
            <h3 class="text-sm font-medium text-error">Extraction Failed</h3>
          </div>
          <p class="text-sm text-base-content/70">
            {@metadata["error"] || "Could not extract data from this document."}
          </p>
        </div>
      <% else %>
        <div class="bg-warning/10 border border-warning/20 rounded-lg p-4">
          <div class="flex items-center gap-2 mb-2">
            <.icon name="hero-question-mark-circle" class="size-5 text-warning" />
            <h3 class="text-sm font-medium text-warning">Unknown Document Type</h3>
          </div>
          <p class="text-sm text-base-content/70">
            Could not determine the document type. Source: {@metadata["filename"]}
          </p>
        </div>

        <%= if @metadata && map_size(@metadata) > 2 do %>
          <div class="bg-base-200/50 rounded-lg p-4">
            <h3 class="text-sm font-medium text-base-content mb-2">Extracted Data</h3>
            <div class="overflow-auto max-h-48">
              <pre class="text-xs font-mono">{Jason.encode!(@metadata, pretty: true)}</pre>
            </div>
          </div>
        <% end %>
      <% end %>
    </div>
    """
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  @doc false
  def normalize_terms(nil), do: ""

  def normalize_terms(terms) when is_binary(terms) do
    case String.downcase(String.trim(terms)) do
      "due on receipt" -> "due_on_receipt"
      "due upon receipt" -> "due_on_receipt"
      t when t in ["15", "net 15", "net15", "net_15"] -> "net_15"
      t when t in ["30", "net 30", "net30", "net_30"] -> "net_30"
      t when t in ["60", "net 60", "net60", "net_60"] -> "net_60"
      _ -> ""
    end
  end

  def normalize_terms(_), do: ""

  defp format_amount(nil), do: "—"

  defp format_amount(amount) when is_number(amount),
    do: "$#{:erlang.float_to_binary(amount / 1, decimals: 2)}"

  defp format_amount(amount) when is_binary(amount), do: "$#{amount}"
  defp format_amount(_), do: "—"

  @doc """
  Normalize a raw extracted line item into the grid/save-path line shape.
  Converts `unit_price` -> `rate`, ensures all values are strings.
  """
  def normalize_line_item(item) do
    %{
      "description" => to_string(item["description"] || ""),
      "quantity" => to_string(item["quantity"] || "1"),
      "rate" => to_string(item["rate"] || item["unit_price"] || ""),
      "amount" => to_string(item["amount"] || ""),
      "item_id" => item["item_id"],
      "account_id" => item["account_id"]
    }
  end

  @doc """
  Normalize a list of extracted line items to the grid/save-path line shape.
  """
  def normalize_line_items(items) when is_list(items) do
    items
    |> Enum.map(&normalize_line_item/1)
    |> case do
      [] -> [LineItemsEditor.initial_line_item()]
      normalized -> normalized
    end
  end

  def normalize_line_items(_), do: [LineItemsEditor.initial_line_item()]
end
