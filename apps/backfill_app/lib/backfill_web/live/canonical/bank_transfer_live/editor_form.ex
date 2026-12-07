# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Canonical.BankTransferLive.EditorForm do
  @moduledoc false
  use BackfillWeb, :html

  alias BackfillWeb.Components.SearchableSelect

  # ============================================================================
  # Transfer Form
  # ============================================================================

  attr(:form, :any, required: true)
  attr(:form_mode, :atom, required: true)
  attr(:command_token, :string, required: true)
  attr(:from_account_id, :string, default: nil)
  attr(:to_account_id, :string, default: nil)
  attr(:account_options, :list, default: [])

  def transfer_form(assigns) do
    ~H"""
    <div class="p-4">
      <.form
        for={@form}
        id="transfer-form"
        phx-change="validate"
        phx-submit="save"
        phx-auto-recover="recover"
        class="space-y-6"
      >
        <input type="hidden" name="_bank_transfer_form_command" value={@command_token} />
        <%!-- Transfer Details --%>
        <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
          <h3 class="text-sm font-medium text-base-content mb-4">Transfer Details</h3>
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Date <span class="text-error">*</span>
              </label>
              <input
                type="date"
                name="transfer[transfer_date]"
                value={@form[:transfer_date].value}
                required
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Amount <span class="text-error">*</span>
              </label>
              <input
                type="number"
                name="transfer[amount]"
                value={@form[:amount].value}
                step="0.01"
                min="0"
                required
                placeholder="0.00"
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                From Account <span class="text-error">*</span>
              </label>
              <.live_component
                module={SearchableSelect}
                id="from-account-select"
                name="transfer[from_account_id]"
                value={@from_account_id}
                options={@account_options}
                placeholder="Select source account..."
                on_select="from_account_selected"
              />
              <p class="mt-1 text-xs text-base-content/50">
                Money will be withdrawn from this account
              </p>
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                To Account <span class="text-error">*</span>
              </label>
              <.live_component
                module={SearchableSelect}
                id="to-account-select"
                name="transfer[to_account_id]"
                value={@to_account_id}
                options={@account_options}
                placeholder="Select destination account..."
                on_select="to_account_selected"
              />
              <p class="mt-1 text-xs text-base-content/50">
                Money will be deposited to this account
              </p>
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Currency
              </label>
              <.styled_select
                name="transfer[currency]"
                value={@form[:currency].value}
                options={BackfillWeb.Live.Canonical.DocumentFormHelpers.currency_options(assigns, @form[:currency].value)}
              />
            </div>

            <div class="col-span-2">
              <label class="block text-sm font-medium text-base-content/70 mb-1">
                Memo
              </label>
              <input
                type="text"
                name="transfer[memo]"
                value={@form[:memo].value}
                placeholder="e.g., Transfer to savings, Credit card payment"
                class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
              />
            </div>
          </div>
        </div>

      </.form>
    </div>
    """
  end
end
