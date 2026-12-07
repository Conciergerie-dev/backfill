# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.PolicyEditorLive do
  @moduledoc """
  LiveView for creating and editing posting rules.

  Features:
  - Rule metadata editing (name, description, category, status)
  - Priority and exclusive flag configuration
  - JSON configuration editor for rule config
  - GL account mapping interface
  - Rule preview with sample data
  - Import/export rule configurations
  """
  use BackfillWeb, :live_view

  alias Backfill.Policies
  alias Backfill.Policies.AccountingPolicy

  @impl true
  def mount(params, _session, socket) do
    tenant_id = get_in(socket.assigns, [:selected_tenant, Access.key(:id)])

    if tenant_admin?(socket) and tenant_id do
      mount_authorized(params, socket, tenant_id)
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  defp mount_authorized(params, socket, tenant_id) do
    socket =
      socket
      |> assign(:current_page, :policies)
      |> assign(:tenant_id, tenant_id)
      |> assign(:active_tab, "basic")
      |> assign(:preview_result, nil)
      |> assign(:config_error, nil)

    if connected?(socket) do
      case params do
        %{"id" => id} -> load_existing_policy(socket, tenant_id, id)
        _ -> load_new_policy(socket, tenant_id)
      end
    else
      # Changeset creation doesn't hit DB, safe for disconnected render
      load_new_policy(socket, tenant_id)
    end
  end

  defp tenant_admin?(socket) do
    case socket.assigns[:current_tenant_user] do
      %{role: :admin} -> true
      %{role: "admin"} -> true
      _ -> false
    end
  end

  defp load_existing_policy(socket, tenant_id, id) do
    case Policies.get_policy(tenant_id, id) do
      %AccountingPolicy{is_template: false, tenant_id: ^tenant_id} = policy ->
        config_json = format_json(policy.policy_config || %{})

        {:ok,
         socket
         |> assign(:page_title, "Edit Rule")
         |> assign(:policy, policy)
         |> assign(:config_json, config_json)
         |> assign(:form, to_form(Policies.change_policy(policy)))}

      %AccountingPolicy{is_template: true} ->
        {:ok,
         socket
         |> put_flash(:error, "Templates are read-only. Clone a template to customize it.")
         |> push_navigate(to: policies_path(socket))}

      _ ->
        {:ok,
         socket
         |> put_flash(:error, "Rule not found")
         |> push_navigate(to: policies_path(socket))}
    end
  end

  defp load_new_policy(socket, tenant_id) do
    changeset =
      Policies.change_policy(%AccountingPolicy{}, %{
        tenant_id: tenant_id,
        policy_type: "custom",
        status: "draft"
      })

    {:ok,
     socket
     |> assign(:page_title, "Create Rule")
     |> assign(:policy, nil)
     |> assign(:config_json, "{\n  \n}")
     |> assign(:form, to_form(changeset))}
  end

  @impl true
  def handle_params(_params, _url, socket) do
    {:noreply, socket}
  end

  @impl true
  def handle_event("switch_tab", %{"tab" => tab}, socket) do
    {:noreply, assign(socket, :active_tab, tab)}
  end

  @impl true
  def handle_event("validate", %{"accounting_policy" => params}, socket) do
    changeset =
      (socket.assigns.policy || %AccountingPolicy{})
      |> Policies.change_policy(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset))}
  end

  @impl true
  def handle_event("update_config", %{"config" => config_json}, socket) do
    case Jason.decode(config_json) do
      {:ok, _parsed} ->
        {:noreply,
         socket
         |> assign(:config_json, config_json)
         |> assign(:config_error, nil)}

      {:error, %Jason.DecodeError{position: pos}} ->
        {:noreply, assign(socket, :config_error, "Invalid JSON at position #{pos}")}
    end
  end

  @impl true
  def handle_event("save", %{"accounting_policy" => params}, socket) do
    # Parse and merge config
    config =
      case Jason.decode(socket.assigns.config_json) do
        {:ok, parsed} -> parsed
        {:error, _} -> %{}
      end

    params =
      params
      |> Map.put("tenant_id", socket.assigns.tenant_id)
      |> Map.put("policy_config", config)

    save_policy(socket, socket.assigns.policy, params)
  end

  @impl true
  def handle_event("run_preview", _params, socket) do
    # Future: Run policy preview with sample data
    sample_result = %{
      journal_entries: [
        %{
          date: Date.utc_today(),
          memo: "Sample invoice #INV-001",
          lines: [
            %{account: "4000 - Revenue", debit: nil, credit: Decimal.new("100.00")},
            %{account: "1200 - Accounts Receivable", debit: Decimal.new("100.00"), credit: nil}
          ]
        }
      ]
    }

    {:noreply, assign(socket, :preview_result, sample_result)}
  end

  @impl true
  def handle_event("export_policy", _params, socket) do
    policy = socket.assigns.policy

    if policy do
      export_data = %{
        name: policy.name,
        description: policy.description,
        category: policy.category,
        priority: policy.priority,
        exclusive: policy.exclusive,
        policy_config: policy.policy_config
      }

      {:noreply,
       push_event(socket, "download", %{
         filename: "policy_#{policy.id}.json",
         content: Jason.encode!(export_data, pretty: true)
       })}
    else
      {:noreply, put_flash(socket, :error, "Save the rule first before exporting")}
    end
  end

  @impl true
  def handle_event("import_policy", %{"file" => file_content}, socket) do
    case Jason.decode(file_content) do
      {:ok, data} ->
        changeset =
          (socket.assigns.policy || %AccountingPolicy{})
          |> Policies.change_policy(%{
            name: data["name"],
            description: data["description"],
            category: data["category"],
            priority: data["priority"],
            exclusive: data["exclusive"]
          })

        config_json = format_json(data["policy_config"] || %{})

        {:noreply,
         socket
         |> assign(:form, to_form(changeset))
         |> assign(:config_json, config_json)
         |> put_flash(:success, "Rule imported successfully")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Invalid JSON file")}
    end
  end

  defp save_policy(socket, nil, params) do
    params = Map.put(params, "policy_type", "custom")

    case Policies.create_policy(params, actor: socket.assigns[:actor]) do
      {:ok, _policy} ->
        {:noreply,
         socket
         |> put_flash(:success, "Rule created successfully")
         |> push_navigate(to: policies_path(socket))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "This rule cannot be modified")}
    end
  end

  defp save_policy(socket, policy, params) do
    case Policies.update_policy(policy, params, actor: socket.assigns[:actor]) do
      {:ok, _policy} ->
        {:noreply,
         socket
         |> put_flash(:success, "Rule updated successfully")
         |> push_navigate(to: policies_path(socket))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset))}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "This rule cannot be modified")}
    end
  end

  defp policies_path(_socket_or_assigns) do
    ~p"/policies"
  end

  defp format_json(map) when is_map(map) do
    Jason.encode!(map, pretty: true)
  end

  defp format_json(_), do: "{\n  \n}"

  @impl true
  def render(assigns) do
    ~H"""
    <div class="h-full flex flex-col overflow-hidden">
      <!-- Header -->
      <div class="shrink-0 border-b border-neutral px-6 py-4">
        <div class="flex items-center justify-between">
          <div class="flex items-center gap-4">
            <.link
              navigate={policies_path(assigns)}
              class="p-2 rounded-lg text-base-content/60 hover:text-base-content hover:bg-base-200"
            >
              <.icon name="hero-arrow-left" class="size-5" />
            </.link>
            <div>
              <h1 class="text-xl font-semibold text-base-content">
                {if @policy, do: "Edit Rule", else: "Create Rule"}
              </h1>
              <p class="text-sm text-base-content/60">
                {if @policy, do: @policy.name, else: "Configure a new posting rule"}
              </p>
            </div>
          </div>

          <div class="flex items-center gap-3">
            <%= if @policy do %>
              <button
                phx-click="export_policy"
                class="px-3 py-2 text-sm font-medium text-base-content/70 hover:text-base-content border border-neutral rounded-full hover:bg-base-200"
              >
                <.icon name="hero-arrow-down-tray" class="size-4 mr-1" /> Export
              </button>
            <% end %>

            <button
              type="submit"
              form="policy-form"
              class="px-4 py-2 text-sm font-medium text-primary-content bg-primary rounded-full hover:bg-primary/90"
            >
              {if @policy, do: "Save Changes", else: "Create Rule"}
            </button>
          </div>
        </div>
      </div>

      <!-- Tabs -->
      <div class="shrink-0 border-b border-neutral px-6">
        <nav class="flex gap-1 -mb-px">
          <.tab_button tab="basic" active={@active_tab} label="Basic Info" />
          <.tab_button tab="config" active={@active_tab} label="Configuration" />
          <.tab_button tab="mappings" active={@active_tab} label="Account Mappings" />
          <.tab_button tab="preview" active={@active_tab} label="Preview" />
        </nav>
      </div>

      <!-- Content -->
      <div class="flex-1 overflow-y-auto p-6">
        <.form
          for={@form}
          id="policy-form"
          phx-change="validate"
          phx-submit="save"
          class="max-w-4xl mx-auto"
        >
          <%= case @active_tab do %>
            <% "basic" -> %>
              <.basic_info_tab form={@form} />
            <% "config" -> %>
              <.config_tab config_json={@config_json} config_error={@config_error} />
            <% "mappings" -> %>
              <.mappings_tab />
            <% "preview" -> %>
              <.preview_tab preview_result={@preview_result} />
            <% _ -> %>
              <.basic_info_tab form={@form} />
          <% end %>
        </.form>
      </div>
    </div>
    """
  end

  attr(:tab, :string, required: true)
  attr(:active, :string, required: true)
  attr(:label, :string, required: true)

  defp tab_button(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="switch_tab"
      phx-value-tab={@tab}
      class={[
        "px-4 py-3 text-sm font-medium border-b-2 transition-colors",
        @active == @tab && "border-primary text-primary",
        @active != @tab && "border-transparent text-base-content/60 hover:text-base-content hover:border-neutral"
      ]}
    >
      {@label}
    </button>
    """
  end

  attr(:form, :any, required: true)

  defp basic_info_tab(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="bg-base-100 rounded-lg border border-neutral p-6 space-y-6">
        <h2 class="text-lg font-medium text-base-content">Basic Information</h2>

        <.input
          field={@form[:name]}
          type="text"
          label="Rule Name"
          placeholder="e.g., SaaS Revenue Recognition"
          required
        />

        <.input
          field={@form[:description]}
          type="textarea"
          label="Description"
          placeholder="Describe how this rule works and when it applies"
          rows="3"
        />

        <div class="grid grid-cols-2 gap-4">
          <.input
            field={@form[:category]}
            type="select"
            label="Category"
            options={[
              {"SaaS", "saas"},
              {"E-commerce", "ecommerce"},
              {"Fintech", "fintech"},
              {"Marketplace", "marketplace"},
              {"Custom", "custom"}
            ]}
            prompt="Select category"
          />

          <.input
            field={@form[:status]}
            type="select"
            label="Status"
            options={[
              {"Draft", "draft"},
              {"Active", "active"},
              {"Archived", "archived"}
            ]}
          />
        </div>
      </div>

      <div class="bg-base-100 rounded-lg border border-neutral p-6 space-y-6">
        <h2 class="text-lg font-medium text-base-content">Priority & Execution</h2>

        <div class="grid grid-cols-2 gap-4">
          <.input
            field={@form[:priority]}
            type="number"
            label="Priority"
            placeholder="100"
          />

          <div class="pt-8">
            <label class="flex items-center gap-3 cursor-pointer">
              <input
                type="checkbox"
                name={@form[:exclusive].name}
                value="true"
                checked={@form[:exclusive].value == true}
                class="checkbox checkbox-primary"
              />
              <span class="text-sm text-base-content">
                Exclusive (stops further policies)
              </span>
            </label>
          </div>
        </div>

        <p class="text-sm text-base-content/60">
          Lower priority numbers run first. Exclusive policies prevent subsequent policies from running.
        </p>
      </div>
    </div>
    """
  end

  attr(:config_json, :string, required: true)
  attr(:config_error, :string, default: nil)

  defp config_tab(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="bg-base-100 rounded-lg border border-neutral p-6 space-y-4">
        <div class="flex items-center justify-between">
          <h2 class="text-lg font-medium text-base-content">Rule Configuration</h2>
          <span class="text-xs text-base-content/50 font-mono">JSON</span>
        </div>

        <p class="text-sm text-base-content/60">
          Define the rule configuration as JSON. This controls account mappings, thresholds, and business logic.
        </p>

        <div class="relative">
          <textarea
            name="config"
            phx-blur="update_config"
            phx-debounce="500"
            rows="20"
            spellcheck="false"
            class={[
              "w-full font-mono text-sm p-4 rounded-lg border bg-base-200 text-base-content resize-y",
              @config_error && "border-error",
              !@config_error && "border-neutral focus:border-primary"
            ]}
          >{@config_json}</textarea>

          <%= if @config_error do %>
            <p class="mt-2 text-sm text-error">{@config_error}</p>
          <% end %>
        </div>
      </div>

      <div class="bg-info/10 border border-info/30 rounded-lg p-4">
        <h3 class="text-sm font-medium text-info mb-2">Configuration Reference</h3>
        <div class="text-xs text-base-content/70 font-mono space-y-1">
          <p>accounts: Map of account codes to GL account numbers</p>
          <p>recognition_method: "point_in_time" | "over_time"</p>
          <p>thresholds: Condition thresholds for rule evaluation</p>
        </div>
      </div>
    </div>
    """
  end

  defp mappings_tab(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="bg-base-100 rounded-lg border border-neutral p-6">
        <h2 class="text-lg font-medium text-base-content mb-4">GL Account Mappings</h2>

        <p class="text-sm text-base-content/60 mb-6">
          Map document fields to general ledger accounts for journal entry generation.
        </p>

        <div class="space-y-4">
          <.mapping_row
            label="Income Account"
            field="revenue"
            placeholder="4000"
            description="Credit account for recognized revenue"
          />
          <.mapping_row
            label="Deferred Revenue"
            field="deferred_revenue"
            placeholder="2400"
            description="Liability account for unearned revenue"
          />
          <.mapping_row
            label="Accounts Receivable"
            field="accounts_receivable"
            placeholder="1200"
            description="Debit account for customer invoices"
          />
          <.mapping_row
            label="Sales Tax Payable"
            field="sales_tax"
            placeholder="2300"
            description="Credit account for collected taxes"
          />
        </div>
      </div>

      <div class="bg-warning/10 border border-warning/30 rounded-lg p-4">
        <div class="flex items-start gap-3">
          <.icon name="hero-exclamation-triangle" class="size-5 text-warning shrink-0 mt-0.5" />
          <div>
            <h3 class="text-sm font-medium text-warning">Work in Progress</h3>
            <p class="text-sm text-base-content/70 mt-1">
              The visual account mapping interface is under development. For now, configure mappings in the Configuration tab using JSON.
            </p>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr(:label, :string, required: true)
  attr(:field, :string, required: true)
  attr(:placeholder, :string, required: true)
  attr(:description, :string, required: true)

  defp mapping_row(assigns) do
    ~H"""
    <div class="flex items-center gap-4 p-4 bg-base-200/50 rounded-lg">
      <div class="flex-1">
        <label class="text-sm font-medium text-base-content">{@label}</label>
        <p class="text-xs text-base-content/60">{@description}</p>
      </div>
      <input
        type="text"
        placeholder={@placeholder}
        disabled
        class="w-32 px-3 py-2 text-sm font-mono bg-base-100 border border-neutral rounded-lg text-base-content/50"
      />
    </div>
    """
  end

  attr(:preview_result, :map, default: nil)

  defp preview_tab(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="bg-base-100 rounded-lg border border-neutral p-6">
        <div class="flex items-center justify-between mb-4">
          <h2 class="text-lg font-medium text-base-content">Rule Preview</h2>
          <button
            type="button"
            phx-click="run_preview"
            class="px-4 py-2 text-sm font-medium text-base-content border border-neutral rounded-full hover:bg-base-200"
          >
            <.icon name="hero-play" class="size-4 mr-1" /> Run Preview
          </button>
        </div>

        <p class="text-sm text-base-content/60 mb-6">
          Test your rule against sample data to see the resulting journal entries.
        </p>

        <%= if @preview_result do %>
          <div class="space-y-4">
            <%= for entry <- @preview_result.journal_entries do %>
              <div class="border border-neutral rounded-lg overflow-hidden">
                <div class="bg-base-200/50 px-4 py-2 border-b border-neutral">
                  <div class="flex items-center justify-between">
                    <span class="text-sm font-medium text-base-content">{entry.memo}</span>
                    <span class="text-xs text-base-content/60">{entry.date}</span>
                  </div>
                </div>
                <table class="w-full text-sm">
                  <thead class="bg-base-200/30">
                    <tr>
                      <th class="px-4 py-2 text-left text-xs font-medium text-base-content/60">Account</th>
                      <th class="px-4 py-2 text-right text-xs font-medium text-base-content/60">Debit</th>
                      <th class="px-4 py-2 text-right text-xs font-medium text-base-content/60">Credit</th>
                    </tr>
                  </thead>
                  <tbody class="divide-y divide-neutral/50">
                    <%= for line <- entry.lines do %>
                      <tr>
                        <td class="px-4 py-2 text-base-content">{line.account}</td>
                        <td class="px-4 py-2 text-right font-mono text-base-content">
                          {if line.debit, do: "$#{line.debit}", else: ""}
                        </td>
                        <td class="px-4 py-2 text-right font-mono text-base-content">
                          {if line.credit, do: "$#{line.credit}", else: ""}
                        </td>
                      </tr>
                    <% end %>
                  </tbody>
                </table>
              </div>
            <% end %>
          </div>
        <% else %>
          <div class="text-center py-12 text-base-content/50">
            <.icon name="hero-document-magnifying-glass" class="size-12 mx-auto mb-4 opacity-50" />
            <p>Click "Run Preview" to test your rule</p>
          </div>
        <% end %>
      </div>
    </div>
    """
  end
end
