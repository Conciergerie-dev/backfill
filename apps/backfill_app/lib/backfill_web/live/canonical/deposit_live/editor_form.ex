# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.DepositLive.EditorForm do
  @moduledoc false
  use BackfillWeb, :html

  alias BackfillWeb.Components.SearchableSelect
  alias BackfillWeb.Helpers.Formatting

  # ============================================================================
  # Deposit Form
  # ============================================================================

  attr(:form, :any, required: true)
  attr(:form_mode, :atom, required: true)
  attr(:deposit_form_command_token, :string, required: true)
  attr(:deposit_to_account_id, :string, default: nil)
  attr(:account_options, :list, default: [])
  attr(:deposit_line_account_options, :list, default: [])
  attr(:form_deposit_lines, :list, default: [])
  attr(:available_payments, :list, default: [])
  attr(:available_receipts, :list, default: [])

  def deposit_form(assigns) do
    ~H"""
    <div class="p-4">
      <.form
        for={@form}
        id="deposit-form"
        phx-change="validate"
        phx-submit="save"
        phx-auto-recover="recover"
        class="space-y-6"
      >
        <input
          type="hidden"
          name="_deposit_form_command"
          value={@deposit_form_command_token}
        />
        <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
          <h3 class="text-sm font-medium text-base-content mb-4">Deposit Details</h3>
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Deposit Date <span class="text-error">*</span>
              </label>
              <input
                type="date"
                name="deposit[deposit_date]"
                value={@form[:deposit_date].value}
                required
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Document Number
              </label>
              <input
                type="text"
                name="deposit[document_number]"
                value={@form[:document_number].value}
                placeholder="e.g., DEP-001"
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Deposit To Account <span class="text-error">*</span>
              </label>
              <.live_component
                module={SearchableSelect}
                id="deposit-to-account-select"
                name="deposit[deposit_to_account_id]"
                value={@deposit_to_account_id}
                options={@account_options}
                placeholder="Select bank account..."
                on_select="deposit_to_account_selected"
              />
              <p class="mt-1 text-xs text-base-content/50">
                Which bank account receives this deposit
              </p>
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Currency
              </label>
              <.styled_select
                name="deposit[currency]"
                value={@form[:currency].value}
                options={
                  BackfillWeb.Live.Canonical.DocumentFormHelpers.currency_options(
                    assigns,
                    @form[:currency].value
                  )
                }
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Status
              </label>
              <.styled_select
                name="deposit[status]"
                value={@form[:status].value}
                options={
                  [{"Pending", "pending"}, {"Deposited", "deposited"}] ++
                    if(@form_mode == :edit, do: [{"Void", "void"}], else: [])
                }
              />
            </div>

            <div class="col-span-2">
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Memo
              </label>
              <input
                type="text"
                name="deposit[memo]"
                value={@form[:memo].value}
                placeholder="e.g., Weekly deposit, Customer payments"
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>
          </div>
        </div>

        <%!-- Deposit Lines --%>
        <div class="bg-base-100 rounded-lg border border-neutral p-4">
          <div class="flex items-center justify-between mb-4">
            <h3 class="text-sm font-semibold text-base-content">Deposit Lines</h3>
            <button
              type="button"
              phx-click="add_deposit_line"
              class="btn btn-ghost btn-xs gap-1"
            >
              <.icon name="hero-plus" class="size-3.5" /> Add Line
            </button>
          </div>
          <div class="space-y-3">
            <%= for {line, idx} <- Enum.with_index(@form_deposit_lines) do %>
              <div class="bg-base-200/30 rounded-lg border border-neutral p-3">
                <div class="flex items-start gap-3">
                  <div class="flex-1 space-y-3">
                    <%!-- Row 1: Type selector + Document selector --%>
                    <div class="grid grid-cols-3 gap-3">
                      <div>
                        <label class="block text-xs font-medium text-base-content/60 mb-1">
                          Type
                        </label>
                        <select
                          name={"deposit_lines[#{idx}][source_document_type]"}
                          class="w-full px-2 py-1.5 text-sm border border-neutral rounded bg-base-100"
                        >
                          <option value="payment" selected={line["source_document_type"] == "payment"}>
                            Payment
                          </option>
                          <option
                            value="sales_receipt"
                            selected={line["source_document_type"] == "sales_receipt"}
                          >
                            Sales Receipt
                          </option>
                          <option value="other" selected={line["source_document_type"] == "other"}>
                            Other Funds
                          </option>
                        </select>
                      </div>
                      <div class="col-span-2">
                        <%= if line["source_document_type"] in ["payment", "sales_receipt"] do %>
                          <label class="block text-xs font-medium text-base-content/60 mb-1">
                            Select {if line["source_document_type"] == "payment",
                              do: "Payment",
                              else: "Sales Receipt"}
                          </label>
                          <.live_component
                            module={SearchableSelect}
                            id={"deposit-line-doc-#{idx}-#{line["source_document_type"]}"}
                            name={"deposit_lines[#{idx}][source_document_id]"}
                            value={line["source_document_id"]}
                            options={
                              if line["source_document_type"] == "payment",
                                do: @available_payments,
                                else: @available_receipts
                            }
                            placeholder={
                              if line["source_document_type"] == "payment",
                                do: "Search payments...",
                                else: "Search sales receipts..."
                            }
                            on_select="deposit_line_doc_selected"
                            transaction_id={to_string(idx)}
                          />
                        <% else %>
                          <label class="block text-xs font-medium text-base-content/60 mb-1">
                            Description
                          </label>
                          <input
                            type="text"
                            name={"deposit_lines[#{idx}][description]"}
                            value={line["description"]}
                            placeholder="Description of deposit item"
                            class="w-full px-2 py-1.5 text-sm border border-neutral rounded bg-base-100"
                          />
                        <% end %>
                      </div>
                    </div>
                    <%!-- Row 2: Account (for other) / Description (when doc selected) + Amount --%>
                    <div class="grid grid-cols-3 gap-3">
                      <div class="col-span-2">
                        <%= if line["source_document_type"] == "other" do %>
                          <label class="block text-xs font-medium text-base-content/60 mb-1">
                            Account
                          </label>
                          <.live_component
                            module={SearchableSelect}
                            id={"deposit-line-account-#{idx}"}
                            name={"deposit_lines[#{idx}][account_id]"}
                            value={line["account_id"]}
                            options={@deposit_line_account_options}
                            placeholder="Select account..."
                            on_select="deposit_line_account_selected"
                            transaction_id={to_string(idx)}
                          />
                        <% else %>
                          <%= if line["source_document_id"] do %>
                            <span class="text-xs text-base-content/60">
                              {line["description"]}
                            </span>
                          <% end %>
                        <% end %>
                      </div>
                      <div>
                        <label class="block text-xs font-medium text-base-content/60 mb-1">
                          Amount
                        </label>
                        <input
                          type="number"
                          name={"deposit_lines[#{idx}][amount]"}
                          value={line["amount"]}
                          step="0.01"
                          min="0"
                          placeholder="0.00"
                          class="w-full px-2 py-1.5 text-sm border border-neutral rounded bg-base-100 text-right"
                        />
                      </div>
                    </div>
                  </div>
                  <%!-- Remove button --%>
                  <button
                    type="button"
                    phx-click="remove_deposit_line"
                    phx-value-index={idx}
                    class="mt-5 text-base-content/40 hover:text-error"
                  >
                    <.icon name="hero-x-mark" class="size-4" />
                  </button>
                </div>
                <%!-- Hidden fields for document reference data (not covered by visible inputs) --%>
                <input
                  type="hidden"
                  name={"deposit_lines[#{idx}][line_key]"}
                  value={line["line_key"] || ""}
                />
                <input
                  type="hidden"
                  name={"deposit_lines[#{idx}][line_ref]"}
                  value={line["line_ref"] || ""}
                />
                <input
                  type="hidden"
                  name={"deposit_lines[#{idx}][source_document_number]"}
                  value={line["source_document_number"] || ""}
                />
                <input
                  type="hidden"
                  name={"deposit_lines[#{idx}][customer_id]"}
                  value={line["customer_id"] || ""}
                />
                <input
                  type="hidden"
                  name={"deposit_lines[#{idx}][account_id]"}
                  value={line["account_id"] || ""}
                />
                <%= if line["source_document_type"] in ["payment", "sales_receipt"] do %>
                  <input
                    type="hidden"
                    name={"deposit_lines[#{idx}][description]"}
                    value={line["description"] || ""}
                  />
                <% end %>
              </div>
            <% end %>
          </div>

          <%!-- Running total --%>
          <div class="mt-4 pt-3 border-t border-neutral flex justify-end">
            <div class="text-sm font-medium">
              Total:
              <span class="tabular-nums">
                {Formatting.format_currency(
                  calculate_form_total(@form_deposit_lines),
                  @form[:currency].value
                )}
              </span>
            </div>
          </div>
        </div>
      </.form>
    </div>
    """
  end

  defp calculate_form_total(lines) do
    Enum.reduce(lines, Decimal.new(0), fn line, acc ->
      case Decimal.parse(line["amount"] || "") do
        {d, _} -> Decimal.add(acc, d)
        :error -> acc
      end
    end)
  end
end
