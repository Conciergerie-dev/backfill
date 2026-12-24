# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SettingsLive.AccountingTab do
  use BackfillWeb, :live_component

  alias Backfill.Tenants
  alias Backfill.Domains.Platform
  alias Backfill.Finance.QontoAutomation
  alias Backfill.Money.Currency
  alias Backfill.Dimension.Settings, as: DimensionSettings
  alias Backfill.Workers.{BankTransactionRuleEvaluationWorker, QontoAutomationWorker}

  import BackfillWeb.CoreComponents, only: [styled_select: 1]
  import BackfillWeb.SettingsLive, only: [settings_card: 1]

  @months [
    {1, "January"},
    {2, "February"},
    {3, "March"},
    {4, "April"},
    {5, "May"},
    {6, "June"},
    {7, "July"},
    {8, "August"},
    {9, "September"},
    {10, "October"},
    {11, "November"},
    {12, "December"}
  ]

  @impl true
  def update(assigns, socket) do
    tenant = assigns.tenant
    dim_settings = DimensionSettings.get(tenant)

    socket =
      socket
      |> assign(:tenant, tenant)
      |> assign(:actor, assigns[:actor])
      |> assign(:dimension_tracking, dim_settings["dimension_tracking"])
      |> assign_new(:automation_preview, fn -> nil end)

    socket =
      if connected?(socket) && !socket.assigns[:loaded] do
        socket
        |> load_accounting_data()
        |> assign(:loaded, true)
      else
        socket
        |> assign(:slot_coverage, %{assigned: 0, total: 0, missing: [], assigned_slots: []})
        |> assign(:doc_type_readiness, [])
        |> assign(:loaded, false)
      end

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :months, @months)

    ~H"""
    <div class="space-y-6">
      <.settings_card
        title="Functional Currency"
        description="The currency used to balance your general ledger and financial statements."
      >
        <.form
          for={%{}}
          as={:currency}
          id="functional-currency-form"
          phx-submit="update_functional_currency"
          phx-target={@myself}
          class="space-y-4"
        >
          <div class="max-w-sm">
            <label class="block text-sm font-medium text-base-content mb-1">
              Functional Currency
            </label>
            <.styled_select
              name="currency[functional_currency]"
              value={@tenant.functional_currency}
              options={Currency.options()}
            />
            <p class="text-xs text-base-content/50 mt-1">
              This setting locks after the first journal entry is posted. A later change requires a controlled ledger conversion.
            </p>
          </div>
          <div class="flex items-center gap-3">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Functional Currency
            </button>
          </div>
        </.form>
      </.settings_card>

      <.live_component
        :if={@tenant.currency_capability != :single_currency}
        module={BackfillWeb.SettingsLive.ExchangeRatesComponent}
        id="exchange-rates"
        tenant={@tenant}
        actor={@actor}
      />

      <.settings_card title="Fiscal Year" description="Configure your organization's fiscal year.">
        <.form
          for={%{}}
          as={:fiscal}
          phx-submit="update_fiscal_year"
          phx-target={@myself}
          class="space-y-4"
        >
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">
                Fiscal Year Start
              </label>
              <.styled_select
                name="fiscal[start_month]"
                value={@tenant.fiscal_year_start_month}
                options={Enum.map(@months, fn {num, name} -> {name, num} end)}
              />
              <p class="text-xs text-base-content/50 mt-1">First month of your fiscal year</p>
            </div>
            <div>
              <label class="block text-sm font-medium text-base-content mb-1">Posting Mode</label>
              <.styled_select
                name="fiscal[posting_mode]"
                value={@tenant.posting_mode}
                options={[{"Auto-post", "auto_post"}, {"Require Approval", "require_approval"}]}
              />
              <p class="text-xs text-base-content/50 mt-1">How journal entries are posted</p>
            </div>
          </div>
          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Fiscal Settings
            </button>
          </div>
        </.form>
      </.settings_card>

      <.settings_card
        title="Period Close"
        description="Set the last accounting date that should be locked for posting."
      >
        <div class="space-y-5">
          <.form
            for={%{}}
            as={:period_close}
            id="period-close-form"
            phx-submit="update_closing_date"
            phx-target={@myself}
            class="space-y-4"
          >
            <div class="grid grid-cols-2 gap-4">
              <div>
                <label class="block text-sm font-medium text-base-content mb-1">
                  Books Closed Through
                </label>
                <input
                  type="date"
                  name="period_close[books_closed_through]"
                  value={date_input_value(@tenant.books_closed_through)}
                  class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                />
                <p class="text-xs text-base-content/50 mt-1">
                  Entries dated on or before this single closed-through date are blocked.
                </p>
              </div>
              <div>
                <label class="block text-sm font-medium text-base-content mb-1">
                  Enforcement
                </label>
                <.styled_select
                  name="period_close[closing_date_enforcement]"
                  value={@tenant.closing_date_enforcement || :password}
                  options={[
                    {"Allow password override", "password"},
                    {"Hard block", "hard_block"}
                  ]}
                />
                <p class="text-xs text-base-content/50 mt-1">
                  Password mode allows admin overrides; hard block rejects all locked-period entries.
                </p>
              </div>
            </div>
            <div class="flex items-center gap-3 pt-2">
              <button
                type="submit"
                phx-disable-with="Saving..."
                class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
              >
                Save Period Close
              </button>
              <button
                type="button"
                phx-click="clear_closing_date"
                phx-target={@myself}
                class="px-4 py-2 text-sm font-medium rounded-full bg-base-200 hover:bg-base-300"
              >
                Clear Date
              </button>
            </div>
          </.form>

          <%= if (@tenant.closing_date_enforcement || :password) == :password do %>
            <div class="border-t border-neutral pt-4">
              <.form
                for={%{}}
                as={:period_close_password}
                id="period-close-password-form"
                phx-submit="set_closing_password"
                phx-target={@myself}
                class="space-y-3"
              >
                <div>
                  <label class="block text-sm font-medium text-base-content mb-1">
                    Closing-Date Password
                  </label>
                  <div class="flex flex-col gap-3 md:flex-row md:items-start">
                    <input
                      type="password"
                      name="period_close_password[password]"
                      autocomplete="new-password"
                      class="h-10 w-full px-3 text-sm border border-neutral rounded-lg bg-base-100 focus:ring-2 focus:ring-primary"
                      required
                    />
                    <div class="flex shrink-0 gap-2">
                      <button
                        type="submit"
                        phx-disable-with="Saving..."
                        class="h-10 px-4 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
                      >
                        Set Password
                      </button>
                      <button
                        type="button"
                        phx-click="clear_closing_password"
                        phx-target={@myself}
                        disabled={is_nil(@tenant.closing_date_password_hash)}
                        class="h-10 px-4 text-sm font-medium rounded-full bg-base-200 hover:bg-base-300 disabled:opacity-50"
                      >
                        Clear
                      </button>
                    </div>
                  </div>
                  <p class="text-xs text-base-content/50 mt-1">
                    {if @tenant.closing_date_password_hash,
                      do: "Password configured",
                      else: "No password configured"}
                  </p>
                </div>
              </.form>
            </div>
          <% end %>
        </div>
      </.settings_card>

      <.settings_card
        title="VAT"
        description="Whether this company deducts the VAT it pays on purchases."
      >
        <p :if={Backfill.Vat.Deduction.setting(@tenant.vat_settings) == :unset} id="vat-settings-unset" class="text-sm text-warning mb-3">
          Not set: purchases with VAT cannot be posted until you choose.
        </p>
        <.form
          for={%{}}
          as={:vat}
          id="vat-settings-form"
          phx-submit="update_vat_settings"
          phx-target={@myself}
          class="space-y-3"
        >
          <div class="flex flex-wrap items-center gap-4 text-sm" role="radiogroup" aria-label="Deducts VAT">
            <label :for={{value, label} <- [{"full", "Yes"}, {"none", "No"}, {"partial", "Partially"}]} class="flex items-center gap-2 cursor-pointer">
              <input
                type="radio"
                id={"vat-deduction-#{value}"}
                name="vat[deduction]"
                value={value}
                class="radio radio-sm"
                checked={@tenant.vat_settings["deduction"] == value}
              />
              {label}
            </label>
          </div>
          <div>
            <label for="vat-coefficient" class="block text-sm font-medium text-base-content mb-1">
              Deduction coefficient (%), when partially
            </label>
            <input
              type="number"
              id="vat-coefficient"
              name="vat[coefficient]"
              min="0"
              max="100"
              step="0.01"
              value={@tenant.vat_settings["coefficient"]}
              class="input input-bordered input-sm w-32"
            />
          </div>
          <button type="submit" id="vat-settings-save" class="btn btn-primary btn-sm">Save</button>
        </.form>
      </.settings_card>

      <.settings_card
        title="Qonto automation"
        description="What Backfill validates alone on Qonto transactions. Off by default."
      >
        <.form
          for={%{}}
          as={:automation}
          id="automation-settings-form"
          phx-submit="update_automation_settings"
          phx-target={@myself}
          class="space-y-3"
        >
          <label
            :for={
              {switch, title, help} <- [
                {"post_expenses", "Post expenses whose account is known",
                 "Money going out only. The account comes from a rule, an approved document, or the Qonto category under €600."},
                {"post_recognized", "Post sales, refunds and transfers that a rule recognizes",
                 "Only when one of your transaction rules sets the type and the account. Do not also enter the invoice of such a sale: its revenue would count twice."},
                {"approve_documents", "Approve documents that match their transaction",
                 "Exact amount and fully read. The account comes from the vendor's approved bills or from the transaction."}
              ]
            }
            class="flex items-start gap-3 text-sm cursor-pointer"
          >
            <input
              type="checkbox"
              id={"automation-#{switch}"}
              name={"automation[#{switch}]"}
              value="true"
              checked={QontoAutomation.since(@tenant, switch) != nil}
              class="checkbox checkbox-sm mt-0.5"
            />
            <span>
              <span class="font-medium text-base-content">{title}</span>
              <span class="block text-xs text-base-content/60">{help}</span>
            </span>
          </label>
          <p class="text-xs text-base-content/60">
            Runs every hour, on transactions imported after you turn it on. The ones already here wait for the button below the preview.
          </p>
          <div class="flex gap-2">
            <button type="submit" id="automation-settings-save" class="btn btn-primary btn-sm">Save</button>
            <button
              type="button"
              id="automation-preview"
              phx-click="preview_automation"
              phx-target={@myself}
              phx-disable-with="Counting..."
              class="btn btn-ghost btn-sm"
            >
              Try on existing transactions
            </button>
          </div>
        </.form>
        <div :if={@automation_preview} id="automation-preview-result" class="mt-3 text-sm" role="status">
          <p>On the transactions already here, without changing anything:</p>
          <ul class="list-disc pl-5 mt-1">
            <li>{@automation_preview.expenses} expenses would be posted</li>
            <li>
              {@automation_preview.recognized} sales, refunds and transfers would be posted by their rule
            </li>
            <li>{@automation_preview.documents} documents would be approved</li>
            <li>
              {@automation_preview.without_account} need an account first ({@automation_preview.vendors_without_account} different names)
            </li>
            <li :for={{reason, count} <- @automation_preview.documents_left}>
              {count} document(s) wait for you: {document_left(reason)}
            </li>
          </ul>
          <button
            :if={Enum.any?(["approve_documents", "post_expenses", "post_recognized"], &QontoAutomation.since(@tenant, &1))}
            type="button"
            id="automation-run-existing"
            phx-click="run_automation_on_existing"
            phx-target={@myself}
            data-confirm="Apply the saved switches to the transactions already here? This posts entries in your ledger."
            class="btn btn-primary btn-sm mt-3"
          >
            Apply to existing transactions
          </button>
        </div>
      </.settings_card>

      <.settings_card
        title="Approval Settings"
        description="Configure which document types require approval before journal entries are posted."
      >
        <.form
          for={%{}}
          as={:approval}
          phx-submit="update_approval_settings"
          phx-target={@myself}
          class="space-y-3"
        >
          <div class="space-y-2">
            <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg cursor-pointer">
              <div>
                <span class="text-sm font-medium text-base-content">Invoices</span>
                <p class="text-xs text-base-content/50">
                  Review revenue recognition before it hits the ledger
                </p>
              </div>
              <input
                type="checkbox"
                name="approval[invoice]"
                value="true"
                checked={@tenant.approval_settings["invoice"]}
                class="toggle toggle-primary toggle-sm"
              />
            </label>
            <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg cursor-pointer">
              <div>
                <span class="text-sm font-medium text-base-content">Vendor Bills</span>
                <p class="text-xs text-base-content/50">
                  Enforce purchase approval policies on AP entries
                </p>
              </div>
              <input
                type="checkbox"
                name="approval[vendor_bill]"
                value="true"
                checked={@tenant.approval_settings["vendor_bill"]}
                class="toggle toggle-primary toggle-sm"
              />
            </label>
            <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg cursor-pointer">
              <div>
                <span class="text-sm font-medium text-base-content">Expenses</span>
                <p class="text-xs text-base-content/50">
                  Require sign-off on employee and operational spend
                </p>
              </div>
              <input
                type="checkbox"
                name="approval[expense]"
                value="true"
                checked={@tenant.approval_settings["expense"]}
                class="toggle toggle-primary toggle-sm"
              />
            </label>
            <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg cursor-pointer">
              <div>
                <span class="text-sm font-medium text-base-content">Credit Memos</span>
                <p class="text-xs text-base-content/50">
                  Gate AR/AP adjustments that write off or reduce balances
                </p>
              </div>
              <input
                type="checkbox"
                name="approval[credit_memo]"
                value="true"
                checked={@tenant.approval_settings["credit_memo"]}
                class="toggle toggle-primary toggle-sm"
              />
            </label>
            <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg cursor-pointer">
              <div>
                <span class="text-sm font-medium text-base-content">Sales Receipts</span>
                <p class="text-xs text-base-content/50">
                  Review point-of-sale revenue before posting
                </p>
              </div>
              <input
                type="checkbox"
                name="approval[sales_receipt]"
                value="true"
                checked={@tenant.approval_settings["sales_receipt"]}
                class="toggle toggle-primary toggle-sm"
              />
            </label>
            <label class="flex items-center justify-between p-3 bg-base-200/50 rounded-lg cursor-pointer">
              <div>
                <span class="text-sm font-medium text-base-content">Purchase Orders</span>
                <p class="text-xs text-base-content/50">
                  Require approval before purchase orders are finalized
                </p>
              </div>
              <input
                type="checkbox"
                name="approval[purchase_order]"
                value="true"
                checked={@tenant.approval_settings["purchase_order"]}
                class="toggle toggle-primary toggle-sm"
              />
            </label>
          </div>
          <p class="text-xs text-base-content/40 mt-1">
            Enabling approval for a type will apply to all existing draft documents of that type.
          </p>
          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Approval Settings
            </button>
          </div>
        </.form>
      </.settings_card>

      <.settings_card
        title="Class & Location Tracking"
        description="Control how classes and locations are assigned on transactions."
      >
        <form phx-submit="update_dimension_settings" phx-target={@myself} class="space-y-5">
          <div class="space-y-1.5">
            <label class="flex items-center gap-2 cursor-pointer">
              <input
                type="radio"
                name="dimension_tracking"
                value="per_transaction"
                checked={@dimension_tracking == "per_transaction"}
                class="radio radio-primary radio-sm"
              />
              <span class="text-sm text-base-content">One to entire transaction</span>
            </label>
            <label class="flex items-center gap-2 cursor-pointer">
              <input
                type="radio"
                name="dimension_tracking"
                value="per_line"
                checked={@dimension_tracking == "per_line"}
                class="radio radio-primary radio-sm"
              />
              <span class="text-sm text-base-content">One to each row in transaction</span>
            </label>
          </div>

          <div class="pt-2">
            <button
              type="submit"
              phx-disable-with="Saving..."
              class="px-4 py-2 bg-primary text-primary-content rounded-full hover:bg-primary/90 transition text-sm font-medium"
            >
              Save Tracking Settings
            </button>
          </div>
        </form>
      </.settings_card>

      <.settings_card
        title="Account Slot Assignments"
        description="Slots map document types to your chart of accounts. Missing slots will cause journal entry creation to fail."
      >
        <div class="space-y-4">
          <%!-- Coverage summary --%>
          <div class="flex items-center gap-3">
            <span class="text-sm text-base-content">
              <span class="font-semibold">{@slot_coverage.assigned}</span>/<span class="font-semibold">{@slot_coverage.total}</span> slots assigned
            </span>
            <%= if @slot_coverage.missing != [] do %>
              <span class="px-2 py-0.5 text-xs font-medium rounded-full bg-warning/20 text-warning">
                Action needed
              </span>
            <% else %>
              <span class="px-2 py-0.5 text-xs font-medium rounded-full bg-success/20 text-success">
                All configured
              </span>
            <% end %>
          </div>

          <%!-- Missing slots warning --%>
          <%= if @slot_coverage.missing != [] do %>
            <div class="bg-warning/10 border border-warning/30 rounded-lg p-4">
              <div class="flex items-start gap-3">
                <svg
                  class="w-5 h-5 text-warning mt-0.5 shrink-0"
                  fill="none"
                  stroke="currentColor"
                  viewBox="0 0 24 24"
                >
                  <path
                    stroke-linecap="round"
                    stroke-linejoin="round"
                    stroke-width="2"
                    d="M12 9v2m0 4h.01m-6.938 4h13.856c1.54 0 2.502-1.667 1.732-3L13.732 4c-.77-1.333-2.694-1.333-3.464 0L3.34 16c-.77 1.333.192 3 1.732 3z"
                  />
                </svg>
                <div class="flex-1">
                  <p class="text-sm text-base-content font-medium">Missing slot assignments</p>
                  <p class="text-sm text-base-content/70 mt-1">
                    The following slots need accounts assigned:
                    <span class="font-mono text-xs">{Enum.join(@slot_coverage.missing, ", ")}</span>
                  </p>
                  <.link
                    navigate={~p"/ledger/accounts"}
                    class="mt-2 inline-flex items-center gap-1 text-sm text-primary hover:underline"
                  >
                    Assign accounts in Chart of Accounts
                    <svg class="w-4 h-4" fill="none" stroke="currentColor" viewBox="0 0 24 24">
                      <path
                        stroke-linecap="round"
                        stroke-linejoin="round"
                        stroke-width="2"
                        d="M9 5l7 7-7 7"
                      />
                    </svg>
                  </.link>
                </div>
              </div>
            </div>
          <% end %>

          <%!-- Document type readiness --%>
          <div class="border-t border-neutral pt-4">
            <p class="text-sm font-medium text-base-content mb-3">Document Processing Status</p>
            <div class="grid grid-cols-2 md:grid-cols-4 gap-3">
              <%= for {doc_type, ready, missing} <- @doc_type_readiness do %>
                <div class={[
                  "flex items-start gap-2 p-3 rounded-lg",
                  ready && "bg-success/10",
                  not ready && "bg-base-200/50"
                ]}>
                  <%= if ready do %>
                    <svg
                      class="w-4 h-4 text-success mt-0.5 shrink-0"
                      fill="none"
                      stroke="currentColor"
                      viewBox="0 0 24 24"
                    >
                      <path
                        stroke-linecap="round"
                        stroke-linejoin="round"
                        stroke-width="2"
                        d="M5 13l4 4L19 7"
                      />
                    </svg>
                  <% else %>
                    <svg
                      class="w-4 h-4 text-base-content/40 mt-0.5 shrink-0"
                      fill="none"
                      stroke="currentColor"
                      viewBox="0 0 24 24"
                    >
                      <path
                        stroke-linecap="round"
                        stroke-linejoin="round"
                        stroke-width="2"
                        d="M6 18L18 6M6 6l12 12"
                      />
                    </svg>
                  <% end %>
                  <div class="min-w-0">
                    <span class={[
                      "text-sm font-medium block",
                      ready && "text-success",
                      not ready && "text-base-content/60"
                    ]}>
                      {doc_type}
                    </span>
                    <%= unless ready do %>
                      <span
                        class="text-xs text-base-content/50 block truncate"
                        title={"Needs: #{Enum.join(missing, ", ")}"}
                      >
                        needs {Enum.join(missing, ", ")}
                      </span>
                    <% end %>
                  </div>
                </div>
              <% end %>
            </div>
          </div>
        </div>
      </.settings_card>
    </div>
    """
  end

  # ========================================
  # Event Handlers
  # ========================================

  @impl true
  def handle_event(
        "update_functional_currency",
        %{"currency" => %{"functional_currency" => currency}},
        socket
      ) do
    tenant = socket.assigns.tenant

    case Platform.update_tenant_functional_currency(
           tenant,
           %{functional_currency: currency},
           tenant: tenant.id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Functional currency updated")}

      {:error, error} ->
        {:noreply,
         notify_flash(
           socket,
           :error,
           "Functional currency could not be changed: #{Exception.message(error)}"
         )}
    end
  end

  @impl true
  def handle_event("update_fiscal_year", %{"fiscal" => params}, socket) do
    tenant = socket.assigns.tenant

    update_params = %{
      fiscal_year_start_month: String.to_integer(params["start_month"]),
      posting_mode: String.to_existing_atom(params["posting_mode"])
    }

    case Tenants.update_tenant(tenant, update_params, actor: socket.assigns[:actor]) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.accounting_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated accounting settings",
          metadata: %{changes: diff_changes(tenant, update_params)},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Fiscal settings updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update fiscal settings")}
    end
  end

  def handle_event("update_vat_settings", %{"vat" => params}, socket) do
    tenant = socket.assigns.tenant

    with {:ok, vat_settings} <- Backfill.Vat.Deduction.from_form(params),
         {:ok, updated_tenant} <-
           Tenants.update_tenant(tenant, %{vat_settings: vat_settings},
             actor: socket.assigns[:actor]
           ) do
      send(self(), {:tenant_updated, updated_tenant})

      Backfill.Audit.log(tenant.id, %{
        actor_type: "user",
        actor_id: actor_id(socket),
        actor_label: actor_label(socket),
        action: "settings.vat_updated",
        resource_type: "tenant",
        resource_id: tenant.id,
        summary: "Updated VAT deduction",
        metadata: %{vat_settings: vat_settings},
        ip_address: actor_ip(socket)
      })

      socket = assign(socket, :tenant, updated_tenant)

      case ensure_vat_accounts(vat_settings, tenant.id, socket.assigns[:actor]) do
        :ok ->
          {:noreply, notify_flash(socket, :success, "VAT settings updated")}

        {:error, {:vat_account_conflict, code}} ->
          {:noreply,
           notify_flash(
             socket,
             :error,
             "Account #{code} exists under another name: assign the VAT recoverable slot in the chart of accounts."
           )}

        {:error, _reason} ->
          {:noreply,
           notify_flash(
             socket,
             :error,
             "VAT settings saved, but the VAT accounts could not be created"
           )}
      end
    else
      {:error, :invalid_coefficient} ->
        {:noreply,
         notify_flash(socket, :error, "The deduction coefficient must be between 0 and 100")}

      {:error, _reason} ->
        {:noreply, notify_flash(socket, :error, "Failed to update VAT settings")}
    end
  end

  def handle_event("preview_automation", _params, socket),
    do:
      {:noreply,
       assign(socket, :automation_preview, QontoAutomation.preview(socket.assigns.tenant))}

  def handle_event("run_automation_on_existing", _params, socket) do
    tenant = socket.assigns.tenant

    %{tenant_id: tenant.id, existing: true}
    |> QontoAutomationWorker.new(meta: %{tenant_id: tenant.id})
    |> Oban.insert()
    |> case do
      {:ok, _job} ->
        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.automation_run_on_existing",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Applied Qonto automation to existing transactions",
          metadata: %{automation_settings: tenant.automation_settings},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:automation_preview, nil)
         |> notify_flash(:success, "Started. The Inbox empties as it goes.")}

      {:error, _reason} ->
        {:noreply, notify_flash(socket, :error, "Failed to start the automation")}
    end
  end

  def handle_event("update_automation_settings", params, socket) do
    tenant = socket.assigns.tenant
    settings = QontoAutomation.from_form(params["automation"] || %{}, tenant)

    case Tenants.update_tenant(tenant, %{automation_settings: settings},
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})
        # Gives the waiting transactions the accounts their rules and Qonto categories know.
        %{tenant_id: tenant.id, evaluate_pending: true}
        |> BankTransactionRuleEvaluationWorker.new(meta: %{tenant_id: tenant.id})
        |> Oban.insert()

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.automation_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated Qonto automation",
          metadata: %{automation_settings: settings},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Qonto automation updated")}

      {:error, _reason} ->
        {:noreply, notify_flash(socket, :error, "Failed to update Qonto automation")}
    end
  end

  def handle_event("update_approval_settings", %{"approval" => params}, socket) do
    tenant = socket.assigns.tenant

    # Checkboxes only send value when checked; absent keys mean unchecked
    approval_settings = %{
      "invoice" => params["invoice"] == "true",
      "vendor_bill" => params["vendor_bill"] == "true",
      "expense" => params["expense"] == "true",
      "credit_memo" => params["credit_memo"] == "true",
      "sales_receipt" => params["sales_receipt"] == "true",
      "purchase_order" => params["purchase_order"] == "true"
    }

    case Tenants.update_tenant(
           tenant,
           %{approval_settings: approval_settings},
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.approval_settings_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated approval settings",
          metadata: %{approval_settings: approval_settings},
          ip_address: actor_ip(socket)
        })

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Approval settings updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update approval settings")}
    end
  end

  def handle_event("update_approval_settings", _params, socket) do
    # All checkboxes unchecked — no "approval" key in params
    handle_event("update_approval_settings", %{"approval" => %{}}, socket)
  end

  def handle_event("update_closing_date", %{"period_close" => params}, socket) do
    tenant = socket.assigns.tenant

    with {:ok, books_closed_through} <- parse_optional_date(params["books_closed_through"]),
         {:ok, enforcement} <- parse_closing_date_enforcement(params["closing_date_enforcement"]) do
      case Tenants.set_closing_date(
             tenant,
             %{
               books_closed_through: books_closed_through,
               closing_date_enforcement: enforcement
             },
             actor: socket.assigns[:actor]
           ) do
        {:ok, updated_tenant} ->
          send(self(), {:tenant_updated, updated_tenant})

          {:noreply,
           socket
           |> assign(:tenant, updated_tenant)
           |> notify_flash(:success, "Period close settings updated")}

        {:error, _changeset} ->
          {:noreply, notify_flash(socket, :error, "Failed to update period close settings")}
      end
    else
      _ ->
        {:noreply, notify_flash(socket, :error, "Invalid period close settings")}
    end
  end

  def handle_event("clear_closing_date", _params, socket) do
    tenant = socket.assigns.tenant

    case Tenants.set_closing_date(
           tenant,
           %{
             books_closed_through: nil,
             closing_date_enforcement: tenant.closing_date_enforcement || :password
           },
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Closing date cleared")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to clear closing date")}
    end
  end

  def handle_event("set_closing_password", %{"period_close_password" => params}, socket) do
    tenant = socket.assigns.tenant

    case Tenants.set_closing_date_password(tenant, params["password"],
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Closing-date password updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update closing-date password")}
    end
  end

  def handle_event("clear_closing_password", _params, socket) do
    tenant = socket.assigns.tenant

    case Tenants.clear_closing_date_password(tenant, actor: socket.assigns[:actor]) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> notify_flash(:success, "Closing-date password cleared")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to clear closing-date password")}
    end
  end

  def handle_event("update_dimension_settings", params, socket) do
    tenant = socket.assigns.tenant

    dimension_settings =
      (tenant.dimension_settings || %{})
      |> maybe_put_tracking("dimension_tracking", params["dimension_tracking"])

    case Tenants.update_tenant(
           tenant,
           %{dimension_settings: dimension_settings},
           actor: socket.assigns[:actor]
         ) do
      {:ok, updated_tenant} ->
        send(self(), {:tenant_updated, updated_tenant})

        Backfill.Audit.log(tenant.id, %{
          actor_type: "user",
          actor_id: actor_id(socket),
          actor_label: actor_label(socket),
          action: "settings.dimension_tracking_updated",
          resource_type: "tenant",
          resource_id: tenant.id,
          summary: "Updated dimension tracking settings",
          metadata: %{dimension_settings: dimension_settings},
          ip_address: actor_ip(socket)
        })

        dim_settings = DimensionSettings.get(updated_tenant)

        {:noreply,
         socket
         |> assign(:tenant, updated_tenant)
         |> assign(:dimension_tracking, dim_settings["dimension_tracking"])
         |> notify_flash(:success, "Tracking settings updated")}

      {:error, _changeset} ->
        {:noreply, notify_flash(socket, :error, "Failed to update tracking settings")}
    end
  end

  # ========================================
  # Private Helpers
  # ========================================

  defp notify_flash(socket, kind, msg) do
    send(self(), {:put_flash, kind, msg})
    socket
  end

  defp date_input_value(%Date{} = date), do: Date.to_iso8601(date)
  defp date_input_value(_), do: ""

  defp parse_optional_date(nil), do: {:ok, nil}
  defp parse_optional_date(""), do: {:ok, nil}
  defp parse_optional_date(%Date{} = date), do: {:ok, date}
  defp parse_optional_date(value) when is_binary(value), do: Date.from_iso8601(value)
  defp parse_optional_date(_), do: {:error, :invalid_date}

  defp parse_closing_date_enforcement("password"), do: {:ok, :password}
  defp parse_closing_date_enforcement("hard_block"), do: {:ok, :hard_block}
  defp parse_closing_date_enforcement(:password), do: {:ok, :password}
  defp parse_closing_date_enforcement(:hard_block), do: {:ok, :hard_block}
  defp parse_closing_date_enforcement(_), do: {:error, :invalid_enforcement}

  defp maybe_put_tracking(settings, _key, nil), do: settings

  defp maybe_put_tracking(settings, key, value) when value in ["per_transaction", "per_line"],
    do: Map.put(settings, key, value)

  defp maybe_put_tracking(settings, _key, _value), do: settings

  defp diff_changes(old_record, new_params) do
    Enum.reduce(new_params, %{}, fn {key, new_val}, acc ->
      atom_key = if is_binary(key), do: String.to_existing_atom(key), else: key
      old_val = Map.get(old_record, atom_key)
      new_str = to_diff_string(new_val)
      old_str = to_diff_string(old_val)

      if old_str == new_str do
        acc
      else
        Map.put(acc, key, %{from: old_str, to: new_str})
      end
    end)
  end

  defp to_diff_string(nil), do: nil
  defp to_diff_string(v) when is_binary(v), do: v
  defp to_diff_string(v) when is_atom(v), do: Atom.to_string(v)
  defp to_diff_string(v) when is_number(v), do: to_string(v)
  defp to_diff_string(v), do: inspect(v)

  defp actor_id(%{assigns: %{actor: %Backfill.Actor{user: %{id: id}}}}), do: id
  defp actor_id(_), do: nil

  defp actor_label(%{assigns: %{actor: %Backfill.Actor{user: user}}}),
    do: user.name || user.email

  defp actor_label(_), do: nil

  defp actor_ip(%{assigns: %{actor: %Backfill.Actor{ip_address: ip}}}), do: ip
  defp actor_ip(_), do: nil

  defp load_accounting_data(socket) do
    tenant = socket.assigns.tenant

    slot_coverage =
      if tenant do
        Backfill.Policies.Config.check_slot_coverage(tenant.id)
      else
        %{assigned: 0, total: 0, missing: [], assigned_slots: []}
      end

    doc_type_readiness = calculate_doc_type_readiness(slot_coverage)

    socket
    |> assign(:slot_coverage, slot_coverage)
    |> assign(:doc_type_readiness, doc_type_readiness)
  end

  defp calculate_doc_type_readiness(slot_coverage) do
    assigned = MapSet.new(slot_coverage.assigned_slots)

    [
      {"Expenses", ["expense"]},
      {"Invoices", ["ar", "revenue"]},
      {"Payments", ["ar", "cash"]},
      {"Vendor Bills", ["ap", "expense"]},
      {"Bill Payments", ["ap", "cash"]},
      {"Sales Receipts", ["revenue", "cash"]},
      {"Stripe Payouts", ["stripe_clearing", "bank"]},
      {"Stripe Fees", ["stripe_clearing", "stripe_fees"]}
    ]
    |> Enum.map(fn {name, required} ->
      missing = Enum.reject(required, &MapSet.member?(assigned, &1))
      {name, missing == [], missing}
    end)
  end

  # Fork: the 445xx accounts a deducting company needs, created outside any transaction for the audit log.
  defp ensure_vat_accounts(%{"deduction" => "none"}, _tenant_id, _actor), do: :ok

  defp ensure_vat_accounts(_settings, tenant_id, actor) do
    Enum.reduce_while(["tax_recoverable", "tax"], :ok, fn slot, :ok ->
      case Backfill.Vat.Accounts.ensure(tenant_id, slot, actor) do
        {:ok, _account} -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp document_left(:no_transaction), do: "no transaction linked"
  defp document_left(:read), do: "not fully read"
  defp document_left(:purchase), do: "not a purchase"
  defp document_left(:amount), do: "amount or currency differs"
  defp document_left(:reconciled), do: "transaction already reconciled"
  defp document_left(:vat), do: "VAT to check"
  defp document_left(:date), do: "date more than 90 days from the payment"
  defp document_left(:vendor), do: "two vendors have this name"
  defp document_left(:account), do: "account unknown"
end
