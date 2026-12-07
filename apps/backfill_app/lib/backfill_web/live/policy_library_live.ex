# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.PolicyLibraryLive do
  @moduledoc """
  LiveView for browsing and managing posting rules.

  Provides a tabbed interface for different rule types:
  - Category Rules: Map expense categories to GL accounts
  - Vendor Rules: Route transactions based on vendor patterns
  - Amount Rules: Route by amount thresholds
  - Advanced: Full JSON editor and templates for power users
  """
  use BackfillWeb, :live_view

  alias Backfill.Finance.DirectoryList
  alias Backfill.Policies
  alias Backfill.Policies.AccountingPolicy
  alias Backfill.Policies.Config, as: PolicyConfig
  alias BackfillWeb.Components.SearchableSelect
  alias BackfillWeb.Helpers.AccountOptions

  import Backfill.MapUtils, only: [maybe_put: 3]

  @impl true
  def mount(_params, _session, socket) do
    tenant_id = get_in(socket.assigns, [:selected_tenant, Access.key(:id)])

    if tenant_admin?(socket) and tenant_id do
      mount_authorized(socket, tenant_id)
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  defp mount_authorized(socket, tenant_id) do
    socket =
      socket
      |> assign(:page_title, "Policies")
      |> assign(:current_page, :policies)
      |> assign(:toolbar_width, :contained)
      |> assign(:tenant_id, tenant_id)
      |> assign(:active_tab, "category")
      |> assign(:show_add_form, false)
      |> assign(:editing_rule_id, nil)
      |> assign(:form_data, %{})
      |> assign(:selected_account_id, nil)
      # Defaults for disconnected render; rules loaded by handle_params
      |> assign(:expense_accounts, [])
      |> assign(:expense_account_groups, [])
      |> assign(:rules, [])
      |> assign(:templates, [])
      |> assign(:custom_policies, [])

    socket =
      if connected?(socket) do
        load_expense_accounts(socket)
      else
        socket
      end

    {:ok, socket}
  end

  defp tenant_admin?(socket) do
    case socket.assigns[:current_tenant_user] do
      %{role: :admin} -> true
      %{role: "admin"} -> true
      _ -> false
    end
  end

  @impl true
  def handle_params(params, _url, socket) do
    tab = Map.get(params, "tab", "category")

    {:noreply,
     socket
     |> assign(:active_tab, tab)
     |> assign(:show_add_form, false)
     |> assign(:editing_rule_id, nil)
     |> assign(:selected_account_id, nil)
     |> load_rules()}
  end

  @impl true
  def handle_event("switch_tab", %{"tab" => tab}, socket) do
    {:noreply, push_patch(socket, to: ~p"/policies?tab=#{tab}")}
  end

  @impl true
  def handle_event("show_add_form", _, socket) do
    {:noreply,
     socket
     |> assign(:show_add_form, true)
     |> assign(:editing_rule_id, nil)
     |> assign(:form_data, %{})
     |> assign(:selected_account_id, nil)}
  end

  @impl true
  def handle_event("cancel_form", _, socket) do
    {:noreply,
     socket
     |> assign(:show_add_form, false)
     |> assign(:editing_rule_id, nil)
     |> assign(:form_data, %{})
     |> assign(:selected_account_id, nil)}
  end

  @impl true
  def handle_event("edit_rule", %{"id" => id}, socket) do
    case Policies.get_policy(socket.assigns.tenant_id, id) do
      %AccountingPolicy{is_template: false} = policy ->
        form_data = extract_form_data(policy, socket.assigns.active_tab)
        account_id = form_data["account_id"]

        {:noreply,
         socket
         |> assign(:show_add_form, true)
         |> assign(:editing_rule_id, id)
         |> assign(:form_data, form_data)
         |> assign(:selected_account_id, account_id)}

      _ ->
        {:noreply, put_flash(socket, :error, "Rule not found")}
    end
  end

  @impl true
  def handle_event("save_rule", %{"rule" => params}, socket) do
    tab = socket.assigns.active_tab
    tenant_id = socket.assigns.tenant_id
    editing_id = socket.assigns.editing_rule_id

    attrs = build_policy_attrs(tab, params, tenant_id)

    result =
      if editing_id do
        case Policies.get_policy(tenant_id, editing_id) do
          %AccountingPolicy{} = policy ->
            Policies.update_policy(policy, attrs, actor: socket.assigns[:actor])

          nil ->
            {:error, :not_found}
        end
      else
        Policies.create_policy(attrs, actor: socket.assigns[:actor])
      end

    case result do
      {:ok, _policy} ->
        action = if editing_id, do: "updated", else: "created"

        {:noreply,
         socket
         |> put_flash(:success, "Rule #{action} successfully")
         |> assign(:show_add_form, false)
         |> assign(:editing_rule_id, nil)
         |> assign(:form_data, %{})
         |> load_rules()}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Failed to save rule")}
    end
  end

  @impl true
  def handle_event("delete_rule", %{"id" => id}, socket) do
    case Policies.get_policy(socket.assigns.tenant_id, id) do
      %AccountingPolicy{} = policy ->
        case Policies.delete_policy(policy, actor: socket.assigns[:actor]) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:success, "Rule deleted")
             |> load_rules()}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Failed to delete rule")}
        end

      nil ->
        {:noreply, put_flash(socket, :error, "Rule not found")}
    end
  end

  @impl true
  def handle_event("filter_category", %{"category" => category}, socket) do
    path = policies_path(socket, %{category: category})
    {:noreply, push_patch(socket, to: path)}
  end

  @impl true
  def handle_event("clone_template", %{"key" => template_key}, socket) do
    case Policies.get_template(template_key) do
      %Backfill.Policies.AccountingPolicy{} = template ->
        attrs = %{
          tenant_id: socket.assigns.tenant_id,
          name: "#{template.name} (Custom)",
          description: template.description,
          policy_type: "custom",
          category: template.category,
          status: "draft",
          policy_code: template.policy_code,
          policy_config: template.policy_config || %{},
          is_template: false,
          template_key: nil
        }

        case Policies.create_policy(attrs, actor: socket.assigns[:actor]) do
          {:ok, policy} ->
            {:noreply,
             socket
             |> put_flash(:success, "Template cloned. You can now customize it.")
             |> push_navigate(to: edit_policy_path(socket, policy.id))}

          {:error, _changeset} ->
            {:noreply, put_flash(socket, :error, "Failed to clone template")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Template not found")}
    end
  end

  @impl true
  def handle_event("delete", %{"id" => id}, socket) do
    case Policies.get_policy(socket.assigns.tenant_id, id) do
      %AccountingPolicy{} = policy ->
        case Policies.delete_policy(policy, actor: socket.assigns[:actor]) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:success, "Rule deleted")
             |> load_policies()}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Failed to delete policy")}
        end

      nil ->
        {:noreply, put_flash(socket, :error, "Policy not found")}
    end
  end

  @impl true
  def handle_event("toggle_status", %{"id" => id}, socket) do
    case Policies.get_policy(socket.assigns.tenant_id, id) do
      %AccountingPolicy{} = policy ->
        new_status = if policy.status == "active", do: "draft", else: "active"

        case Policies.update_policy(policy, %{status: new_status}, actor: socket.assigns[:actor]) do
          {:ok, _} ->
            {:noreply,
             socket
             |> put_flash(:success, "Rule #{new_status}")
             |> load_policies()}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Failed to update policy")}
        end

      nil ->
        {:noreply, put_flash(socket, :error, "Policy not found")}
    end
  end

  @impl true
  def handle_info({"account_selected", %{id: id}}, socket) do
    account_id = if id == "", do: nil, else: id
    {:noreply, assign(socket, :selected_account_id, account_id)}
  end

  defp load_expense_accounts(socket) do
    tenant_id = socket.assigns.tenant_id

    accounts =
      if tenant_id do
        case DirectoryList.expense_accounts(tenant_id, socket.assigns[:actor]) do
          {:ok, accounts} -> accounts
          {:error, _} -> []
        end
      else
        []
      end

    account_groups = AccountOptions.grouped_account_options(accounts)

    socket
    |> assign(:expense_accounts, accounts)
    |> assign(:expense_account_groups, account_groups)
  end

  defp load_rules(socket) do
    tenant_id = socket.assigns.tenant_id
    tab = socket.assigns.active_tab

    rules =
      if tenant_id && tab != "advanced" do
        rule_type = tab_to_rule_type(tab)
        Policies.list_posting_rules(tenant_id, rule_type: rule_type)
      else
        []
      end

    # For advanced tab, also load templates
    {templates, custom_policies} =
      if tab == "advanced" do
        {
          Policies.list_templates(),
          if(tenant_id, do: Policies.list_custom_policies(tenant_id), else: [])
        }
      else
        {[], []}
      end

    socket
    |> assign(:rules, rules)
    |> assign(:templates, templates)
    |> assign(:custom_policies, custom_policies)
  end

  defp tab_to_rule_type("category"), do: "category_match"
  defp tab_to_rule_type("vendor"), do: "vendor_match"
  defp tab_to_rule_type("amount"), do: "amount_threshold"
  defp tab_to_rule_type(_), do: nil

  defp extract_form_data(policy, tab) do
    config = policy.policy_config || %{}

    case tab do
      "category" ->
        %{
          "category" => get_in(config, ["conditions", "category"]) || "",
          "account_id" => config["target_account_id"]
        }

      "vendor" ->
        %{
          "vendor_pattern" => get_in(config, ["conditions", "vendor_pattern"]) || "",
          "account_id" => config["target_account_id"]
        }

      "amount" ->
        %{
          "min_amount" => get_in(config, ["conditions", "min_amount"]) || "",
          "max_amount" => get_in(config, ["conditions", "max_amount"]) || "",
          "account_id" => config["target_account_id"]
        }

      _ ->
        %{}
    end
  end

  defp build_policy_attrs(tab, params, tenant_id) when tab in ["category", "vendor", "amount"] do
    {name, description, conditions} = rule_fields(tab, params)

    %{
      tenant_id: tenant_id,
      name: name,
      description: description,
      policy_type: "custom",
      category: "custom",
      status: "active",
      priority: 100,
      is_template: false,
      policy_config:
        %{
          "rule_type" => tab_to_rule_type(tab),
          "conditions" => conditions,
          "applicable_document_types" => "expense"
        }
        |> maybe_put("target_account_id", params["account"])
    }
  end

  defp build_policy_attrs(_, _params, _tenant_id), do: %{}

  defp rule_fields("category", params) do
    category = params["category"] || ""
    {"Category: #{category}", "Route #{category} expenses", %{"category" => category}}
  end

  defp rule_fields("vendor", params) do
    pattern = params["vendor_pattern"] || ""

    {"Vendor: #{pattern}", "Route transactions from vendors matching '#{pattern}'",
     %{"vendor_pattern" => pattern}}
  end

  defp rule_fields("amount", params) do
    min_amount = parse_amount(params["min_amount"])
    max_amount = parse_amount(params["max_amount"])
    range = amount_range_description(min_amount, max_amount)
    conditions = %{} |> maybe_put("min_amount", min_amount) |> maybe_put("max_amount", max_amount)
    {"Amount: #{range}", "Route expenses #{range}", conditions}
  end

  defp parse_amount(nil), do: nil
  defp parse_amount(""), do: nil

  defp parse_amount(str) when is_binary(str) do
    case Float.parse(str) do
      {num, _} -> num
      :error -> nil
    end
  end

  defp parse_amount(num) when is_number(num), do: num

  defp account_display_name(%{code: code, name: name}) when is_binary(code) and code != "" do
    "#{code} - #{name}"
  end

  defp account_display_name(%{name: name}), do: name

  defp find_account_by_id(accounts, id) when is_binary(id) do
    Enum.find(accounts, fn a -> a.id == id end)
  end

  defp find_account_by_id(_, _), do: nil

  defp amount_range_description(nil, nil), do: "any amount"
  defp amount_range_description(min, nil), do: ">= $#{min}"
  defp amount_range_description(nil, max), do: "<= $#{max}"
  defp amount_range_description(min, max), do: "$#{min} - $#{max}"

  defp load_policies(socket) do
    category = Map.get(socket.assigns, :selected_category, "all")
    tenant_id = socket.assigns.tenant_id

    {templates, custom_policies} =
      if category == "all" do
        {
          Policies.list_templates(),
          if(tenant_id, do: Policies.list_custom_policies(tenant_id), else: [])
        }
      else
        {
          Policies.list_templates_by_category(category),
          if tenant_id do
            Policies.list_policies_by_category(tenant_id, category)
            |> Enum.reject(& &1.is_template)
          else
            []
          end
        }
      end

    socket
    |> assign(:templates, templates)
    |> assign(:custom_policies, custom_policies)
  end

  defp policies_path(_socket_or_assigns, params) do
    ~p"/policies?#{params}"
  end

  defp new_policy_path(_socket_or_assigns) do
    ~p"/policies/new"
  end

  defp edit_policy_path(_socket_or_assigns, policy_id) do
    ~p"/policies/#{policy_id}/edit"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="max-w-7xl mx-auto px-6 py-8 space-y-6">
      <!-- Header -->
      <div class="flex items-center justify-between">
        <div>
          <h1 class="text-2xl font-semibold text-base-content">Posting Rules</h1>
          <p class="text-sm text-base-content/60 mt-1">
            Configure how transactions are posted to the ledger
          </p>
        </div>

        <%= if @active_tab != "advanced" do %>
          <button
            phx-click="show_add_form"
            class="px-4 py-2 text-sm font-medium text-primary-content bg-primary rounded-full hover:bg-primary/90"
          >
            <.icon name="hero-plus" class="size-4 mr-1" /> Add Rule
          </button>
        <% else %>
          <.link
            navigate={new_policy_path(assigns)}
            class="px-4 py-2 text-sm font-medium text-primary-content bg-primary rounded-full hover:bg-primary/90"
          >
            <.icon name="hero-plus" class="size-4 mr-1" /> Create Rule
          </.link>
        <% end %>
      </div>

      <!-- Rule Type Tabs -->
      <div class="border-b border-neutral">
        <nav class="flex gap-1 -mb-px">
          <.rule_tab tab="category" label="Category Rules" active={@active_tab} />
          <.rule_tab tab="vendor" label="Vendor Rules" active={@active_tab} />
          <.rule_tab tab="amount" label="Amount Rules" active={@active_tab} />
          <.rule_tab tab="advanced" label="Advanced" active={@active_tab} />
        </nav>
      </div>

      <!-- Content -->
      <div>
          <%= case @active_tab do %>
            <% "category" -> %>
              <.category_rules_tab
                rules={@rules}
                expense_accounts={@expense_accounts}
                expense_account_groups={@expense_account_groups}
                selected_account_id={@selected_account_id}
                show_add_form={@show_add_form}
                editing_rule_id={@editing_rule_id}
                form_data={@form_data}
              />
            <% "vendor" -> %>
              <.vendor_rules_tab
                rules={@rules}
                expense_accounts={@expense_accounts}
                expense_account_groups={@expense_account_groups}
                selected_account_id={@selected_account_id}
                show_add_form={@show_add_form}
                editing_rule_id={@editing_rule_id}
                form_data={@form_data}
              />
            <% "amount" -> %>
              <.amount_rules_tab
                rules={@rules}
                expense_accounts={@expense_accounts}
                expense_account_groups={@expense_account_groups}
                selected_account_id={@selected_account_id}
                show_add_form={@show_add_form}
                editing_rule_id={@editing_rule_id}
                form_data={@form_data}
              />
            <% "advanced" -> %>
              <.advanced_tab
                templates={@templates}
                custom_policies={@custom_policies}
                edit_policy_path={&edit_policy_path(assigns, &1)}
              />
            <% _ -> %>
              <p>Unknown tab</p>
          <% end %>
      </div>
    </div>
    """
  end

  attr(:tab, :string, required: true)
  attr(:label, :string, required: true)
  attr(:active, :string, required: true)

  defp rule_tab(assigns) do
    ~H"""
    <button
      phx-click="switch_tab"
      phx-value-tab={@tab}
      class={[
        "px-4 py-3 text-sm font-medium border-b-2 transition-colors",
        @tab == @active && "border-primary text-primary",
        @tab != @active &&
          "border-transparent text-base-content/60 hover:text-base-content hover:border-neutral"
      ]}
    >
      {@label}
    </button>
    """
  end

  attr(:rules, :list, required: true)
  attr(:expense_accounts, :list, required: true)
  attr(:expense_account_groups, :list, default: [])
  attr(:selected_account_id, :string, default: nil)
  attr(:show_add_form, :boolean, required: true)
  attr(:editing_rule_id, :string, default: nil)
  attr(:form_data, :map, required: true)

  defp category_rules_tab(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="text-sm text-base-content/60">
        Map expense categories to GL accounts. When an expense is processed,
        its category will determine which account to post to.
      </div>

      <%= if @show_add_form do %>
        <.rule_form tab="category" form_data={@form_data} expense_accounts={@expense_accounts}>
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label class="text-sm font-medium text-base-content">Category Name</label>
              <input
                type="text"
                name="rule[category]"
                value={@form_data["category"] || ""}
                placeholder="e.g., Software, Travel, Office Supplies"
                class="mt-1 w-full px-3 py-2 bg-base-100 border border-neutral rounded-lg text-sm"
              />
            </div>
            <div>
              <label class="text-sm font-medium text-base-content">Post to Account</label>
              <div class="mt-1">
                <.live_component
                  module={SearchableSelect}
                  id="category-account-select"
                  name="rule[account]"
                  value={@selected_account_id}
                  grouped={true}
                  groups={@expense_account_groups}
                  placeholder="Search accounts..."
                  on_select="account_selected"
                />
              </div>
            </div>
          </div>
        </.rule_form>
      <% end %>

      <.rules_table rules={@rules} tab="category" expense_accounts={@expense_accounts} />
    </div>
    """
  end

  attr(:rules, :list, required: true)
  attr(:expense_accounts, :list, required: true)
  attr(:expense_account_groups, :list, default: [])
  attr(:selected_account_id, :string, default: nil)
  attr(:show_add_form, :boolean, required: true)
  attr(:editing_rule_id, :string, default: nil)
  attr(:form_data, :map, required: true)

  defp vendor_rules_tab(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="text-sm text-base-content/60">
        Route transactions based on vendor name patterns. Use regex patterns to match
        multiple vendors (e.g., "AWS|Amazon" matches both).
      </div>

      <%= if @show_add_form do %>
        <.rule_form tab="vendor" form_data={@form_data} expense_accounts={@expense_accounts}>
          <div class="grid grid-cols-2 gap-4">
            <div>
              <label class="text-sm font-medium text-base-content">Vendor Pattern</label>
              <input
                type="text"
                name="rule[vendor_pattern]"
                value={@form_data["vendor_pattern"] || ""}
                placeholder="e.g., AWS|Amazon or Uber"
                class="mt-1 w-full px-3 py-2 bg-base-100 border border-neutral rounded-lg text-sm"
              />
              <p class="mt-1 text-xs text-base-content/50">
                Use | to match multiple patterns
              </p>
            </div>
            <div>
              <label class="text-sm font-medium text-base-content">Post to Account</label>
              <div class="mt-1">
                <.live_component
                  module={SearchableSelect}
                  id="vendor-account-select"
                  name="rule[account]"
                  value={@selected_account_id}
                  grouped={true}
                  groups={@expense_account_groups}
                  placeholder="Search accounts..."
                  on_select="account_selected"
                />
              </div>
            </div>
          </div>
        </.rule_form>
      <% end %>

      <.rules_table rules={@rules} tab="vendor" expense_accounts={@expense_accounts} />
    </div>
    """
  end

  attr(:rules, :list, required: true)
  attr(:expense_accounts, :list, required: true)
  attr(:expense_account_groups, :list, default: [])
  attr(:selected_account_id, :string, default: nil)
  attr(:show_add_form, :boolean, required: true)
  attr(:editing_rule_id, :string, default: nil)
  attr(:form_data, :map, required: true)

  defp amount_rules_tab(assigns) do
    ~H"""
    <div class="space-y-6">
      <div class="text-sm text-base-content/60">
        Route transactions based on amount thresholds. Set minimum and/or maximum
        amounts to trigger specific account routing.
      </div>

      <%= if @show_add_form do %>
        <.rule_form tab="amount" form_data={@form_data} expense_accounts={@expense_accounts}>
          <div class="grid grid-cols-3 gap-4">
            <div>
              <label class="text-sm font-medium text-base-content">Min Amount</label>
              <input
                type="number"
                name="rule[min_amount]"
                value={@form_data["min_amount"] || ""}
                placeholder="0.00"
                step="0.01"
                class="mt-1 w-full px-3 py-2 bg-base-100 border border-neutral rounded-lg text-sm"
              />
            </div>
            <div>
              <label class="text-sm font-medium text-base-content">Max Amount</label>
              <input
                type="number"
                name="rule[max_amount]"
                value={@form_data["max_amount"] || ""}
                placeholder="No limit"
                step="0.01"
                class="mt-1 w-full px-3 py-2 bg-base-100 border border-neutral rounded-lg text-sm"
              />
            </div>
            <div>
              <label class="text-sm font-medium text-base-content">Post to Account</label>
              <div class="mt-1">
                <.live_component
                  module={SearchableSelect}
                  id="amount-account-select"
                  name="rule[account]"
                  value={@selected_account_id}
                  grouped={true}
                  groups={@expense_account_groups}
                  placeholder="Search accounts..."
                  on_select="account_selected"
                />
              </div>
            </div>
          </div>
        </.rule_form>
      <% end %>

      <.rules_table rules={@rules} tab="amount" expense_accounts={@expense_accounts} />
    </div>
    """
  end

  attr(:templates, :list, required: true)
  attr(:custom_policies, :list, required: true)
  attr(:edit_policy_path, :any, required: true)

  defp advanced_tab(assigns) do
    ~H"""
    <div class="space-y-8">
      <!-- Custom Policies Section -->
      <%= if length(@custom_policies) > 0 do %>
        <div class="space-y-4">
          <h2 class="text-lg font-medium text-base-content">Your Rules</h2>
          <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
            <.policy_card
              :for={policy <- @custom_policies}
              policy={policy}
              edit_path={@edit_policy_path.(policy.id)}
            />
          </div>
        </div>
      <% end %>

      <!-- Templates Section -->
      <div class="space-y-4">
        <div>
          <h2 class="text-lg font-medium text-base-content">Rule Templates</h2>
          <p class="text-sm text-base-content/60">
            Start with a template and customize for your business
          </p>
        </div>

        <%= if length(@templates) == 0 do %>
          <div class="bg-base-100 rounded-lg border border-dashed border-neutral p-12 text-center">
            <.icon name="hero-document-text" class="size-12 mx-auto text-base-content/30 mb-4" />
            <p class="text-base-content/60">No templates available</p>
          </div>
        <% else %>
          <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
            <.template_card :for={template <- @templates} template={template} />
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  attr(:tab, :string, required: true)
  attr(:form_data, :map, required: true)
  attr(:expense_accounts, :list, required: true)
  slot(:inner_block, required: true)

  defp rule_form(assigns) do
    ~H"""
    <form phx-submit="save_rule" class="bg-base-200/50 rounded-lg p-4 space-y-4">
      {render_slot(@inner_block)}
      <div class="flex justify-end gap-2">
        <button
          type="button"
          phx-click="cancel_form"
          class="px-4 py-2 text-sm text-base-content/70 hover:text-base-content"
        >
          Cancel
        </button>
        <button
          type="submit"
          class="px-4 py-2 text-sm font-medium text-primary-content bg-primary rounded-lg hover:bg-primary/90"
        >
          Save Rule
        </button>
      </div>
    </form>
    """
  end

  attr(:rules, :list, required: true)
  attr(:tab, :string, required: true)
  attr(:expense_accounts, :list, default: [])

  defp rules_table(assigns) do
    ~H"""
    <%= if length(@rules) == 0 do %>
      <div class="bg-base-100 rounded-lg border border-dashed border-neutral p-12 text-center">
        <.icon name="hero-clipboard-document-list" class="size-12 mx-auto text-base-content/30 mb-4" />
        <p class="text-base-content/60">No rules configured yet</p>
        <p class="text-sm text-base-content/40 mt-1">
          Click "Add Rule" to create your first rule
        </p>
      </div>
    <% else %>
      <div class="bg-base-100 rounded-lg border border-neutral overflow-hidden">
        <table class="w-full">
          <thead class="bg-base-200/50">
            <tr>
              <%= case @tab do %>
                <% "category" -> %>
                  <th class="px-4 py-3 text-left text-xs font-medium text-base-content/70 uppercase">
                    Category
                  </th>
                <% "vendor" -> %>
                  <th class="px-4 py-3 text-left text-xs font-medium text-base-content/70 uppercase">
                    Vendor Pattern
                  </th>
                <% "amount" -> %>
                  <th class="px-4 py-3 text-left text-xs font-medium text-base-content/70 uppercase">
                    Amount Range
                  </th>
                <% _ -> %>
                  <th class="px-4 py-3 text-left text-xs font-medium text-base-content/70 uppercase">
                    Rule
                  </th>
              <% end %>
              <th class="px-4 py-3 text-left text-xs font-medium text-base-content/70 uppercase">
                Account
              </th>
              <th class="px-4 py-3 text-left text-xs font-medium text-base-content/70 uppercase">
                Status
              </th>
              <th class="px-4 py-3 text-right text-xs font-medium text-base-content/70 uppercase">
                Actions
              </th>
            </tr>
          </thead>
          <tbody class="divide-y divide-neutral">
            <%= for rule <- @rules do %>
              <tr class="hover:bg-base-200/30">
                <td class="px-4 py-3">
                  <.rule_value rule={rule} tab={@tab} />
                </td>
                <td class="px-4 py-3 text-sm text-base-content/80">
                  <% account = find_account_by_id(@expense_accounts, get_in(rule.policy_config, ["target_account_id"])) %>
                  {if account, do: account_display_name(account), else: "-"}
                </td>
                <td class="px-4 py-3">
                  <.status_badge status={rule.status} />
                </td>
                <td class="px-4 py-3 text-right">
                  <div class="flex items-center justify-end gap-2">
                    <button
                      phx-click="toggle_status"
                      phx-value-id={rule.id}
                      class={[
                        "px-2 py-1 text-xs rounded",
                        rule.status == "active" && "text-warning hover:bg-warning/10",
                        rule.status != "active" && "text-success hover:bg-success/10"
                      ]}
                    >
                      {if rule.status == "active", do: "Disable", else: "Enable"}
                    </button>
                    <button
                      phx-click="edit_rule"
                      phx-value-id={rule.id}
                      class="px-2 py-1 text-xs text-base-content/70 hover:text-base-content"
                    >
                      Edit
                    </button>
                    <button
                      phx-click="delete_rule"
                      phx-value-id={rule.id}
                      data-confirm="Delete this rule?"
                      class="px-2 py-1 text-xs text-error hover:bg-error/10 rounded"
                    >
                      Delete
                    </button>
                  </div>
                </td>
              </tr>
            <% end %>
          </tbody>
        </table>
      </div>
    <% end %>
    """
  end

  attr(:rule, :map, required: true)
  attr(:tab, :string, required: true)

  defp rule_value(assigns) do
    config = assigns.rule.policy_config || %{}
    conditions = config["conditions"] || %{}

    value =
      case assigns.tab do
        "category" -> conditions["category"] || "-"
        "vendor" -> conditions["vendor_pattern"] || "-"
        "amount" -> format_amount_range(conditions)
        _ -> "-"
      end

    assigns = assign(assigns, :value, value)

    ~H"""
    <span class="text-sm text-base-content">{@value}</span>
    """
  end

  defp format_amount_range(conditions) do
    min = conditions["min_amount"]
    max = conditions["max_amount"]

    cond do
      min && max -> "$#{min} - $#{max}"
      min -> ">= $#{min}"
      max -> "<= $#{max}"
      true -> "Any"
    end
  end

  attr(:policy, :map, required: true)
  attr(:edit_path, :string, required: true)

  defp policy_card(assigns) do
    required_slots = PolicyConfig.required_slots_for_category(assigns.policy.category)
    assigns = assign(assigns, :required_slots, required_slots)

    ~H"""
    <div class="bg-base-100 rounded-lg border border-neutral p-5 hover:border-primary/50 transition-colors">
      <div class="flex items-start justify-between gap-3 mb-3">
        <h3 class="text-base font-medium text-base-content line-clamp-1">
          {@policy.name}
        </h3>
        <.status_badge status={@policy.status} />
      </div>

      <p class="text-sm text-base-content/60 mb-3 line-clamp-2 min-h-[2.5rem]">
        {@policy.description || "No description"}
      </p>

      <div class="flex items-center gap-2 text-xs text-base-content/50 mb-3">
        <.icon name="hero-tag" class="size-3.5" />
        <span class="capitalize">{@policy.category || "general"}</span>
        <span class="text-base-content/30">•</span>
        <span>Priority: {@policy.priority || 100}</span>
      </div>

      <%!-- Required slots --%>
      <div class="mb-4">
        <div class="text-xs text-base-content/50 mb-1.5">Required slots:</div>
        <div class="flex flex-wrap gap-1">
          <%= for slot <- Enum.take(@required_slots, 4) do %>
            <span class="px-1.5 py-0.5 text-xs font-mono bg-base-200 text-base-content/70 rounded">
              {slot}
            </span>
          <% end %>
          <%= if length(@required_slots) > 4 do %>
            <span class="px-1.5 py-0.5 text-xs text-base-content/50">
              +{length(@required_slots) - 4}
            </span>
          <% end %>
        </div>
      </div>

      <div class="flex items-center gap-2">
        <.link
          navigate={@edit_path}
          class="flex-1 px-3 py-1.5 text-sm text-center text-base-content hover:text-primary border border-neutral rounded-full hover:bg-base-200 transition-colors"
        >
          Edit
        </.link>

        <button
          phx-click="toggle_status"
          phx-value-id={@policy.id}
          class={[
            "px-3 py-1.5 text-sm border rounded-full transition-colors",
            @policy.status == "active" && "text-warning border-warning/50 hover:bg-warning/10",
            @policy.status != "active" && "text-success border-success/50 hover:bg-success/10"
          ]}
        >
          {if @policy.status == "active", do: "Deactivate", else: "Activate"}
        </button>

        <button
          phx-click="delete"
          phx-value-id={@policy.id}
          data-confirm="Delete this rule? This cannot be undone."
          class="px-3 py-1.5 text-sm text-error border border-error/50 rounded-full hover:bg-error/10 transition-colors"
        >
          <.icon name="hero-trash" class="size-4" />
        </button>
      </div>
    </div>
    """
  end

  attr(:template, :map, required: true)

  defp template_card(assigns) do
    required_slots = PolicyConfig.required_slots_for_category(assigns.template.category)
    assigns = assign(assigns, :required_slots, required_slots)

    ~H"""
    <div class="bg-gradient-to-br from-primary/5 to-base-100 rounded-lg border border-primary/20 p-5">
      <div class="flex items-start justify-between gap-3 mb-3">
        <h3 class="text-base font-medium text-base-content line-clamp-1">
          {@template.name}
        </h3>
        <span class="shrink-0 px-2 py-0.5 text-xs font-medium bg-primary/20 text-primary rounded">
          Template
        </span>
      </div>

      <p class="text-sm text-base-content/60 mb-3 line-clamp-2 min-h-[2.5rem]">
        {@template.description}
      </p>

      <div class="flex items-center gap-2 text-xs text-base-content/50 mb-3">
        <.icon name="hero-tag" class="size-3.5" />
        <span class="capitalize">{@template.category}</span>
      </div>

      <%!-- Required slots --%>
      <div class="mb-4">
        <div class="text-xs text-base-content/50 mb-1.5">Required slots:</div>
        <div class="flex flex-wrap gap-1">
          <%= for slot <- Enum.take(@required_slots, 5) do %>
            <span class="px-1.5 py-0.5 text-xs font-mono bg-base-200 text-base-content/70 rounded">
              {slot}
            </span>
          <% end %>
          <%= if length(@required_slots) > 5 do %>
            <span class="px-1.5 py-0.5 text-xs text-base-content/50">
              +{length(@required_slots) - 5}
            </span>
          <% end %>
        </div>
      </div>

      <button
        phx-click="clone_template"
        phx-value-key={@template.template_key}
        class="w-full px-3 py-2 text-sm font-medium text-primary bg-primary/10 hover:bg-primary/20 rounded-full transition-colors"
      >
        <.icon name="hero-document-duplicate" class="size-4 mr-1" /> Use Template
      </button>
    </div>
    """
  end

  attr(:status, :string, required: true)

  defp status_badge(assigns) do
    ~H"""
    <span class={[
      "shrink-0 px-2 py-0.5 text-xs font-medium rounded",
      @status == "active" && "bg-success/20 text-success",
      @status == "draft" && "bg-base-300 text-base-content/60",
      @status == "archived" && "bg-warning/20 text-warning"
    ]}>
      {String.capitalize(@status)}
    </span>
    """
  end
end
