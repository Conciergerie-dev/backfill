# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DimensionDefinitionsLive do
  @moduledoc """
  Tenant-scoped Dimension Definition management UI.

  Allows tenant admins to manage dimension keys (and optional allowed values) for FP&A
  slicing across canonical objects, versions, lines, and journal entry lines.
  """
  use BackfillWeb, :live_view

  alias Backfill.Domains.Ledger
  alias Backfill.Ledger.Reports.DimensionStats
  alias BackfillWeb.Components.DimensionInsights
  alias BackfillWeb.Components.ListPage.DetailPane

  import BackfillWeb.Components.Modal

  @type_options [
    {"String (free-form)", :string},
    {"Enum (value set)", :enum},
    {"Number", :number},
    {"Boolean", :boolean},
    {"Reference", :reference}
  ]

  @scope_options [
    {"Invoice", "invoice"},
    {"Payment", "payment"},
    {"Vendor Bill", "vendor_bill"},
    {"Bill Payment", "bill_payment"},
    {"Sales Receipt", "sales_receipt"},
    {"Credit Memo", "credit_memo"},
    {"Refund Receipt", "refund_receipt"},
    {"Payout", "payout"},
    {"Journal Entry", "journal_entry"},
    {"All Documents", "all"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    tenant = socket.assigns.selected_tenant

    socket =
      socket
      |> assign(:tenant, tenant)
      |> assign(:current_page, :dimensions)
      |> assign(:page_title, "Dimensions • Custom")
      |> assign(:type_options, @type_options)
      |> assign(:scope_options, @scope_options)
      |> assign(:definitions, [])
      |> assign(:create_form, to_form(default_create_params(), as: :dimension))
      |> assign(:editing, nil)
      |> assign(:edit_form, nil)
      |> assign(:show_create_form, false)
      |> assign(:selected_definition, nil)
      |> assign(:delete_confirmation, nil)
      |> assign(:show_validation_insights, false)
      |> assign(:validation_stats, nil)

    socket =
      if connected?(socket) do
        load_definitions(socket)
      else
        socket
      end

    {:ok, socket, layout: false}
  end

  @impl true
  def handle_event("toggle_create_form", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_create_form, not socket.assigns.show_create_form)
     |> assign(:create_form, to_form(default_create_params(), as: :dimension))}
  end

  @impl true
  def handle_event("toggle_validation_insights", _params, socket) do
    socket =
      if socket.assigns.show_validation_insights do
        socket
        |> assign(:show_validation_insights, false)
        |> assign(:validation_stats, nil)
      else
        stats = DimensionStats.get_stats(socket.assigns.tenant.id, actor: socket.assigns.actor)

        socket
        |> assign(:show_validation_insights, true)
        |> assign(:validation_stats, stats)
      end

    {:noreply, socket}
  end

  @impl true
  def handle_event("create_definition", %{"dimension" => params}, socket) do
    tenant_id = socket.assigns.tenant.id

    attrs = %{
      tenant_id: tenant_id,
      key: params["key"],
      label: params["label"],
      description: params["description"],
      type: parse_type(params["type"]),
      required_scopes: parse_scopes(params["required_scopes"]),
      config: build_config(params),
      active: true,
      sort_order: parse_sort_order(params["sort_order"])
    }

    case Ledger.create_dimension_definition(attrs,
           tenant: tenant_id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, _definition} ->
        {:noreply,
         socket
         |> put_flash(:success, "Dimension definition created")
         |> assign(:show_create_form, false)
         |> assign(:create_form, to_form(default_create_params(), as: :dimension))
         |> load_definitions()}

      {:error, %Ash.Error.Invalid{} = error} ->
        {:noreply, put_flash(socket, :error, "Unable to create: #{Exception.message(error)}")}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Unable to create: #{inspect(error)}")}
    end
  end

  @impl true
  def handle_event("select_definition", %{"id" => id}, socket) do
    definition = Enum.find(socket.assigns.definitions, &(&1.id == id))

    socket =
      socket
      |> assign(:selected_definition, definition)
      |> assign(
        :page_title,
        if(definition, do: "Dimension • #{definition.label}", else: "Dimensions • Custom")
      )

    {:noreply, socket}
  end

  @impl true
  def handle_event("close_detail", _params, socket) do
    {:noreply,
     socket
     |> assign(:selected_definition, nil)
     |> assign(:page_title, "Dimensions • Custom")}
  end

  @impl true
  def handle_event("edit_definition", %{"id" => id}, socket) do
    tenant_id = socket.assigns.tenant.id

    definition =
      Ledger.get_dimension_definition!(id, tenant: tenant_id, actor: socket.assigns.actor)

    edit_params = %{
      "label" => definition.label,
      "description" => definition.description || "",
      "type" => to_string(definition.type),
      "required_scopes" => definition.required_scopes,
      "use_value_set" => Map.get(definition.config || %{}, "use_value_set", false),
      "allow_custom" => Map.get(definition.config || %{}, "allow_custom", true),
      "sort_order" => to_string(definition.sort_order)
    }

    {:noreply,
     socket
     |> assign(:editing, definition)
     |> assign(:edit_form, to_form(edit_params, as: :dimension))}
  end

  @impl true
  def handle_event("cancel_edit", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign(:edit_form, nil)}
  end

  @impl true
  def handle_event("update_definition", %{"dimension" => params}, socket) do
    tenant_id = socket.assigns.tenant.id
    definition = socket.assigns.editing

    attrs = %{
      label: params["label"],
      description: params["description"],
      type: parse_type(params["type"]),
      required_scopes: parse_scopes(params["required_scopes"]),
      config: build_config(params),
      sort_order: parse_sort_order(params["sort_order"])
    }

    case Ledger.update_dimension_definition(definition, attrs,
           tenant: tenant_id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, _definition} ->
        {:noreply,
         socket
         |> put_flash(:success, "Dimension definition updated")
         |> assign(:editing, nil)
         |> assign(:edit_form, nil)
         |> assign(:selected_definition, nil)
         |> load_definitions()}

      {:error, %Ash.Error.Invalid{} = error} ->
        {:noreply, put_flash(socket, :error, "Unable to update: #{Exception.message(error)}")}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Unable to update: #{inspect(error)}")}
    end
  end

  @impl true
  def handle_event("toggle_active", %{"id" => id}, socket) do
    tenant_id = socket.assigns.tenant.id

    definition =
      Ledger.get_dimension_definition!(id, tenant: tenant_id, actor: socket.assigns.actor)

    result =
      if definition.active do
        Ledger.deactivate_dimension_definition(definition,
          tenant: tenant_id,
          actor: socket.assigns[:actor]
        )
      else
        Ledger.activate_dimension_definition(definition,
          tenant: tenant_id,
          actor: socket.assigns[:actor]
        )
      end

    case result do
      {:ok, updated} ->
        action = if updated.active, do: "activated", else: "deactivated"

        {:noreply,
         socket
         |> put_flash(:success, "Dimension \"#{updated.label}\" #{action}")
         |> assign(:selected_definition, updated)
         |> load_definitions()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Unable to toggle: #{inspect(error)}")}
    end
  end

  @impl true
  def handle_event("confirm_delete", %{"id" => id}, socket) do
    tenant_id = socket.assigns.tenant.id

    definition =
      Ledger.get_dimension_definition!(id, tenant: tenant_id, actor: socket.assigns.actor)

    {:noreply, assign(socket, :delete_confirmation, definition)}
  end

  @impl true
  def handle_event("cancel_delete", _params, socket) do
    {:noreply, assign(socket, :delete_confirmation, nil)}
  end

  @impl true
  def handle_event("delete_definition", _params, socket) do
    tenant_id = socket.assigns.tenant.id
    definition = socket.assigns.delete_confirmation

    # Check if there are values associated with this definition
    values =
      Ledger.list_dimension_values_for_definition!(definition.id,
        tenant: tenant_id,
        actor: socket.assigns.actor
      )

    if Enum.empty?(values) do
      case Ledger.destroy_dimension_definition(definition,
             tenant: tenant_id,
             actor: socket.assigns[:actor]
           ) do
        :ok ->
          {:noreply,
           socket
           |> put_flash(:success, "Dimension \"#{definition.label}\" deleted")
           |> assign(:delete_confirmation, nil)
           |> assign(:selected_definition, nil)
           |> load_definitions()}

        {:error, error} ->
          {:noreply, put_flash(socket, :error, "Unable to delete: #{inspect(error)}")}
      end
    else
      {:noreply,
       socket
       |> put_flash(
         :error,
         "Cannot delete dimension with #{length(values)} value(s). Remove or archive values first."
       )
       |> assign(:delete_confirmation, nil)}
    end
  end

  defp load_definitions(socket) do
    definitions =
      Ledger.list_dimension_definitions!(
        tenant: socket.assigns.tenant.id,
        actor: socket.assigns.actor,
        query: [sort: [sort_order: :asc, key: :asc]]
      )

    assign(socket, :definitions, definitions)
  end

  defp default_create_params do
    %{
      "key" => "",
      "label" => "",
      "description" => "",
      "type" => "string",
      "required_scopes" => [],
      "use_value_set" => false,
      "allow_custom" => true,
      "sort_order" => "0"
    }
  end

  defp parse_type("string"), do: :string
  defp parse_type("enum"), do: :enum
  defp parse_type("number"), do: :number
  defp parse_type("boolean"), do: :boolean
  defp parse_type("reference"), do: :reference
  defp parse_type(atom) when is_atom(atom), do: atom
  defp parse_type(_), do: :string

  defp parse_scopes(nil), do: []
  defp parse_scopes(scopes) when is_list(scopes), do: scopes
  defp parse_scopes(_), do: []

  defp build_config(params) do
    %{
      "use_value_set" => params["use_value_set"] == "true",
      "allow_custom" => params["allow_custom"] == "true"
    }
  end

  defp parse_sort_order(nil), do: 0
  defp parse_sort_order(""), do: 0
  defp parse_sort_order(value) when is_integer(value), do: value

  defp parse_sort_order(value) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, _} -> parsed
      :error -> 0
    end
  end

  defp parse_sort_order(_), do: 0

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app {assigns}>
      <div class="max-w-6xl mx-auto px-6 py-8 space-y-6" id="dimension-definitions">
      <div class="flex items-start justify-between gap-6">
        <div>
          <h1 class="text-xl font-semibold text-base-content">Custom Dimensions</h1>
          <p class="text-sm text-base-content/60 mt-2">
            Define custom dimension keys for slicing canonical objects, versions, and journal entries.
          </p>
        </div>

        <div class="flex items-center gap-2">
          <button
            phx-click="toggle_validation_insights"
            class={[
              "px-4 py-2 text-sm font-medium rounded-full transition-colors",
              if(@show_validation_insights,
                do: "bg-info/15 text-info border border-info/30",
                else: "text-base-content/70 bg-base-200 hover:bg-base-300"
              )
            ]}
            id="toggle-validation-insights-btn"
          >
            <.icon name="hero-chart-bar" class="size-4 inline mr-1" />
            <%= if @show_validation_insights, do: "Hide Insights", else: "Validation Insights" %>
          </button>
          <button
            phx-click="toggle_create_form"
            class="px-4 py-2 text-sm font-medium text-white bg-primary hover:bg-primary/90 rounded-full transition-colors"
            id="toggle-create-form-btn"
          >
            <%= if @show_create_form, do: "Cancel", else: "New Dimension" %>
          </button>
        </div>
      </div>

      <%= if @show_validation_insights and @validation_stats do %>
        <DimensionInsights.panel stats={@validation_stats} />
      <% end %>

      <%= if @show_create_form do %>
        <.create_form
          form={@create_form}
          type_options={@type_options}
          scope_options={@scope_options}
        />
      <% end %>

      <div class="relative flex gap-4 min-h-[520px]">
        <div class={[
          "bg-base-100 border border-neutral rounded-lg overflow-hidden transition-all",
          @selected_definition && "lg:w-1/2",
          !@selected_definition && "w-full"
        ]}>
          <div class="px-6 py-4 border-b border-neutral flex items-center justify-between">
            <h2 class="text-base font-semibold text-base-content">Dimension Definitions</h2>
            <div class="text-sm text-base-content/60">{length(@definitions)} total</div>
          </div>

          <%= if @definitions == [] do %>
            <div class="p-8 text-center">
              <.icon name="hero-adjustments-horizontal" class="size-12 mx-auto text-base-content/30 mb-4" />
              <p class="text-sm text-base-content/60">
                No dimensions defined yet. Create your first dimension to enable FP&A slicing.
              </p>
            </div>
          <% else %>
            <table class="w-full" id="dimensions-table">
              <thead class="bg-base-200">
                <tr class="text-left text-xs font-medium text-base-content/60 uppercase">
                  <th class="px-6 py-3">Key</th>
                  <th class="px-6 py-3">Label</th>
                  <th class="px-6 py-3">Type</th>
                  <th class="px-6 py-3">Required Scopes</th>
                  <th class="px-6 py-3">Status</th>
                </tr>
              </thead>
              <tbody>
                <%= for definition <- @definitions do %>
                  <%= if @editing && @editing.id == definition.id do %>
                    <.edit_row
                      definition={definition}
                      form={@edit_form}
                      type_options={@type_options}
                      scope_options={@scope_options}
                    />
                  <% else %>
                    <.definition_row
                      definition={definition}
                      selected={@selected_definition && @selected_definition.id == definition.id}
                    />
                  <% end %>
                <% end %>
              </tbody>
            </table>
          <% end %>
        </div>

        <%= if @selected_definition do %>
          <DetailPane.detail_pane
            id="dimension-definition-detail-pane"
            title={@selected_definition.label}
            breadcrumbs={[{"Dimensions", "/dimensions/custom"}]}
          >
            <:actions>
              <%= if @selected_definition.type == :enum do %>
                <.link
                  navigate={"/dimensions/custom/#{@selected_definition.id}/values"}
                  class="btn btn-ghost btn-sm"
                >
                  <.icon name="hero-tag" class="size-4" /> Values
                </.link>
              <% end %>
              <button
                type="button"
                phx-click="edit_definition"
                phx-value-id={@selected_definition.id}
                class="btn btn-ghost btn-sm"
                id={"edit-dimension-#{@selected_definition.id}"}
              >
                <.icon name="hero-pencil" class="size-4" /> Edit
              </button>
              <button
                type="button"
                phx-click="toggle_active"
                phx-value-id={@selected_definition.id}
                class="btn btn-ghost btn-sm"
                id={"toggle-dimension-#{@selected_definition.id}"}
              >
                {if @selected_definition.active, do: "Deactivate", else: "Activate"}
              </button>
              <button
                type="button"
                phx-click="confirm_delete"
                phx-value-id={@selected_definition.id}
                class="btn btn-ghost btn-sm text-error"
                id={"delete-dimension-#{@selected_definition.id}"}
              >
                <.icon name="hero-trash" class="size-4" /> Delete
              </button>
            </:actions>

            <.definition_detail definition={@selected_definition} />
          </DetailPane.detail_pane>
        <% end %>
      </div>

      <.confirm_dialog
        :if={@delete_confirmation}
        title="Delete Dimension"
        on_cancel="cancel_delete"
        on_confirm="delete_definition"
        confirm_label="Delete"
        dangerous={true}
        id="delete-confirmation-modal"
        confirm_id="confirm-delete-btn"
      >
        <p class="text-sm text-base-content/80">
          Are you sure you want to delete the dimension <strong>"{@delete_confirmation.label}"</strong> ({@delete_confirmation.key})?
        </p>
        <p class="text-sm text-base-content/60 mt-2">
          This action cannot be undone. If this dimension has associated values,
          you must remove them first.
        </p>
      </.confirm_dialog>
      </div>
    </Layouts.app>
    """
  end

  defp create_form(assigns) do
    ~H"""
    <div class="bg-base-100 border border-neutral rounded-lg p-6 space-y-4" id="create-dimension-form">
      <div>
        <h2 class="text-base font-semibold text-base-content">Create Dimension</h2>
        <p class="text-xs text-base-content/60 mt-1">
          Define a new dimension key. Keys must be lowercase with underscores (e.g., cost_center).
        </p>
      </div>

      <.form for={@form} id="dimension-create-form" phx-submit="create_definition">
        <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
          <div>
            <.input
              field={@form[:key]}
              type="text"
              label="Key"
              placeholder="e.g., cost_center"
              required
              id="dimension-create-key"
            />
            <p class="text-xs text-base-content/50 mt-1">
              Lowercase letters, numbers, and underscores only
            </p>
          </div>
          <.input
            field={@form[:label]}
            type="text"
            label="Display Label"
            placeholder="e.g., Cost Center"
            required
            id="dimension-create-label"
          />
        </div>

        <div class="mt-4">
          <.input
            field={@form[:description]}
            type="textarea"
            label="Description"
            placeholder="Describe when and how this dimension should be used..."
            id="dimension-create-description"
          />
        </div>

        <div class="grid grid-cols-1 md:grid-cols-3 gap-4 mt-4">
          <.input
            field={@form[:type]}
            type="select"
            label="Type"
            options={@type_options}
            id="dimension-create-type"
          />
          <.input
            field={@form[:sort_order]}
            type="number"
            label="Sort Order"
            id="dimension-create-sort-order"
          />
        </div>

        <div class="mt-4">
          <label class="block text-sm font-medium text-base-content mb-2">
            Required Scopes
          </label>
          <p class="text-xs text-base-content/50 mb-2">
            Select document types where this dimension is required for posting
          </p>
          <div class="grid grid-cols-2 md:grid-cols-4 gap-2">
            <%= for {label, value} <- @scope_options do %>
              <label class="flex items-center gap-2 text-sm cursor-pointer">
                <input
                  type="checkbox"
                  name="dimension[required_scopes][]"
                  value={value}
                  checked={value in (@form.params["required_scopes"] || [])}
                  class="checkbox checkbox-sm"
                  id={"dimension-create-scope-#{value}"}
                />
                <span class="text-base-content/80">{label}</span>
              </label>
            <% end %>
          </div>
        </div>

        <div class="mt-4 p-4 bg-base-200 rounded-lg">
          <h3 class="text-sm font-medium text-base-content mb-2">Enum Configuration</h3>
          <p class="text-xs text-base-content/50 mb-3">
            Only applies when type is "Enum (value set)"
          </p>
          <div class="flex flex-wrap gap-4">
            <label class="flex items-center gap-2 text-sm cursor-pointer">
              <input
                type="checkbox"
                name="dimension[use_value_set]"
                value="true"
                checked={@form.params["use_value_set"] == "true"}
                class="checkbox checkbox-sm"
                id="dimension-create-use-value-set"
              />
              <span class="text-base-content/80">Use value set (manage allowed values)</span>
            </label>
            <label class="flex items-center gap-2 text-sm cursor-pointer">
              <input
                type="checkbox"
                name="dimension[allow_custom]"
                value="true"
                checked={@form.params["allow_custom"] != "false"}
                class="checkbox checkbox-sm"
                id="dimension-create-allow-custom"
              />
              <span class="text-base-content/80">Allow custom values</span>
            </label>
          </div>
        </div>

        <div class="flex justify-end gap-3 mt-6">
          <button
            type="button"
            phx-click="toggle_create_form"
            class="px-4 py-2 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-full transition-colors"
          >
            Cancel
          </button>
          <button
            type="submit"
            class="px-4 py-2 text-sm font-medium text-white bg-primary hover:bg-primary/90 rounded-full transition-colors"
            id="dimension-create-submit"
          >
            Create Dimension
          </button>
        </div>
      </.form>
    </div>
    """
  end

  attr(:definition, :map, required: true)
  attr(:selected, :boolean, default: false)

  defp definition_row(assigns) do
    ~H"""
    <tr
      class={[
        "border-b border-neutral last:border-b-0 cursor-pointer transition-colors",
        @selected && "bg-primary/10",
        !@selected && "hover:bg-base-200/50"
      ]}
      id={"dimension-row-#{@definition.id}"}
      phx-click="select_definition"
      phx-value-id={@definition.id}
    >
      <td class="px-6 py-3 text-sm font-mono">{@definition.key}</td>
      <td class="px-6 py-3 text-sm">{@definition.label}</td>
      <td class="px-6 py-3 text-sm">
        <span class={[
          "inline-flex items-center px-2 py-0.5 rounded text-xs font-medium",
          type_badge_class(@definition.type)
        ]}>
          {format_type(@definition.type)}
        </span>
      </td>
      <td class="px-6 py-3 text-sm">
        <%= if @definition.required_scopes == [] do %>
          <span class="text-base-content/40">Optional</span>
        <% else %>
          <div class="flex flex-wrap gap-1">
            <%= for scope <- @definition.required_scopes do %>
              <span class="inline-flex items-center px-1.5 py-0.5 rounded text-xs bg-base-200 text-base-content/80">
                {scope}
              </span>
            <% end %>
          </div>
        <% end %>
      </td>
      <td class="px-6 py-3">
        <span class={[
          "inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium",
          if(@definition.active,
            do: "bg-success/15 text-success",
            else: "bg-base-300 text-base-content/60"
          )
        ]}>
          {if @definition.active, do: "Active", else: "Inactive"}
        </span>
      </td>
    </tr>
    """
  end

  attr(:definition, :map, required: true)

  defp definition_detail(assigns) do
    ~H"""
    <div class="p-6 space-y-6">
      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-4">Dimension Details</h3>
        <dl class="grid grid-cols-2 gap-4 text-sm">
          <div>
            <dt class="text-base-content/60">Label</dt>
            <dd class="font-medium text-base-content">{@definition.label}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Key</dt>
            <dd class="font-medium text-base-content">{@definition.key}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Type</dt>
            <dd class="mt-1">
              <span class={[
                "inline-flex items-center px-2 py-0.5 rounded text-xs font-medium",
                type_badge_class(@definition.type)
              ]}>
                {format_type(@definition.type)}
              </span>
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">Status</dt>
            <dd class="mt-1">
              <span class={[
                "inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium",
                if(@definition.active,
                  do: "bg-success/15 text-success",
                  else: "bg-base-300 text-base-content/60"
                )
              ]}>
                {if @definition.active, do: "Active", else: "Inactive"}
              </span>
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">Sort Order</dt>
            <dd class="font-medium text-base-content">{@definition.sort_order}</dd>
          </div>
        </dl>
      </div>

      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-3">Required Scopes</h3>
        <%= if @definition.required_scopes == [] do %>
          <p class="text-sm text-base-content/50">Optional for all document types.</p>
        <% else %>
          <div class="flex flex-wrap gap-2">
            <%= for scope <- @definition.required_scopes do %>
              <span class="inline-flex items-center px-2 py-1 rounded text-xs bg-base-100 border border-neutral text-base-content/80">
                {scope}
              </span>
            <% end %>
          </div>
        <% end %>
      </div>

      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-3">Configuration</h3>
        <dl class="grid grid-cols-2 gap-4 text-sm">
          <div>
            <dt class="text-base-content/60">Use Value Set</dt>
            <dd class="font-medium text-base-content">
              {if Map.get(@definition.config || %{}, "use_value_set", false), do: "Yes", else: "No"}
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">Allow Custom Values</dt>
            <dd class="font-medium text-base-content">
              {if Map.get(@definition.config || %{}, "allow_custom", true), do: "Yes", else: "No"}
            </dd>
          </div>
        </dl>
      </div>

      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-3">Description</h3>
        <p class="text-sm text-base-content">{@definition.description || "-"}</p>
      </div>
    </div>
    """
  end

  defp edit_row(assigns) do
    ~H"""
    <tr class="border-b border-neutral bg-primary/5" id={"dimension-edit-row-#{@definition.id}"}>
      <td colspan="6" class="px-6 py-4">
        <.form for={@form} id="dimension-edit-form" phx-submit="update_definition">
          <div class="space-y-4">
            <div class="grid grid-cols-1 md:grid-cols-3 gap-4">
              <div>
                <label class="block text-sm font-medium text-base-content mb-1">Key</label>
                <div class="px-3 py-2 text-sm font-mono bg-base-200 rounded-lg text-base-content/60">
                  {@definition.key}
                </div>
                <p class="text-xs text-base-content/50 mt-1">
                  Key cannot be changed after creation
                </p>
              </div>
              <.input
                field={@form[:label]}
                type="text"
                label="Display Label"
                required
                id="dimension-edit-label"
              />
              <.input
                field={@form[:sort_order]}
                type="number"
                label="Sort Order"
                id="dimension-edit-sort-order"
              />
            </div>

            <.input
              field={@form[:description]}
              type="textarea"
              label="Description"
              id="dimension-edit-description"
            />

            <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
              <.input
                field={@form[:type]}
                type="select"
                label="Type"
                options={@type_options}
                id="dimension-edit-type"
              />
            </div>

            <div>
              <label class="block text-sm font-medium text-base-content mb-2">
                Required Scopes
              </label>
              <div class="grid grid-cols-2 md:grid-cols-4 gap-2">
                <%= for {label, value} <- @scope_options do %>
                  <label class="flex items-center gap-2 text-sm cursor-pointer">
                    <input
                      type="checkbox"
                      name="dimension[required_scopes][]"
                      value={value}
                      checked={value in (@form.params["required_scopes"] || [])}
                      class="checkbox checkbox-sm"
                      id={"dimension-edit-scope-#{value}"}
                    />
                    <span class="text-base-content/80">{label}</span>
                  </label>
                <% end %>
              </div>
            </div>

            <div class="p-4 bg-base-200 rounded-lg">
              <h3 class="text-sm font-medium text-base-content mb-2">Enum Configuration</h3>
              <div class="flex flex-wrap gap-4">
                <label class="flex items-center gap-2 text-sm cursor-pointer">
                  <input
                    type="checkbox"
                    name="dimension[use_value_set]"
                    value="true"
                    checked={@form.params["use_value_set"] == true or @form.params["use_value_set"] == "true"}
                    class="checkbox checkbox-sm"
                    id="dimension-edit-use-value-set"
                  />
                  <span class="text-base-content/80">Use value set</span>
                </label>
                <label class="flex items-center gap-2 text-sm cursor-pointer">
                  <input
                    type="checkbox"
                    name="dimension[allow_custom]"
                    value="true"
                    checked={@form.params["allow_custom"] != false and @form.params["allow_custom"] != "false"}
                    class="checkbox checkbox-sm"
                    id="dimension-edit-allow-custom"
                  />
                  <span class="text-base-content/80">Allow custom values</span>
                </label>
              </div>
            </div>

            <div class="flex justify-end gap-3">
              <button
                type="button"
                phx-click="cancel_edit"
                class="px-4 py-2 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-full transition-colors"
              >
                Cancel
              </button>
              <button
                type="submit"
                class="px-4 py-2 text-sm font-medium text-white bg-primary hover:bg-primary/90 rounded-full transition-colors"
                id="dimension-edit-submit"
              >
                Save Changes
              </button>
            </div>
          </div>
        </.form>
      </td>
    </tr>
    """
  end

  defp format_type(:string), do: "String"
  defp format_type(:enum), do: "Enum"
  defp format_type(:number), do: "Number"
  defp format_type(:boolean), do: "Boolean"
  defp format_type(:reference), do: "Reference"
  defp format_type(type), do: to_string(type)

  defp type_badge_class(:string), do: "bg-base-200 text-base-content"
  defp type_badge_class(:enum), do: "bg-info/15 text-info"
  defp type_badge_class(:number), do: "bg-success/15 text-success"
  defp type_badge_class(:boolean), do: "bg-warning/15 text-warning"
  defp type_badge_class(:reference), do: "bg-primary/15 text-primary"
  defp type_badge_class(_), do: "bg-base-200 text-base-content"
end
