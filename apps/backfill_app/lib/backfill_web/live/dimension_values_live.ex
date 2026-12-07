# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.DimensionValuesLive do
  @moduledoc """
  Tenant-scoped Dimension Value management UI.

  Allows tenant admins to manage allowed values for enum-type dimensions, including
  hierarchical parent/child relationships for tree-based rollups.
  """
  use BackfillWeb, :live_view

  alias Backfill.Domains.Ledger
  alias BackfillWeb.Components.ListPage.DetailPane

  import BackfillWeb.Components.Modal

  @impl true
  def mount(%{"id" => definition_id}, _session, socket) do
    tenant = socket.assigns.selected_tenant
    tenant_id = tenant.id

    socket =
      socket
      |> assign(:tenant, tenant)
      |> assign(:definition, nil)
      |> assign(:current_page, :dimensions)
      |> assign(:page_title, "Dimension Values")
      |> assign(:values, [])
      |> assign(:create_form, to_form(default_create_params(), as: :value))
      |> assign(:show_create_form, false)
      |> assign(:selected_value, nil)
      |> assign(:editing, nil)
      |> assign(:edit_form, nil)
      |> assign(:delete_confirmation, nil)

    socket =
      if connected?(socket) do
        definition = Ledger.get_dimension_definition!(definition_id, tenant: tenant_id)

        socket
        |> assign(:definition, definition)
        |> assign(:page_title, values_title(definition))
        |> load_values()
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
     |> assign(:create_form, to_form(default_create_params(), as: :value))}
  end

  @impl true
  def handle_event("create_value", %{"value" => params}, socket) do
    tenant_id = socket.assigns.tenant.id
    definition = socket.assigns.definition

    attrs = %{
      tenant_id: tenant_id,
      dimension_definition_id: definition.id,
      value: params["value"],
      label: params["label"],
      description: params["description"],
      parent_id: parse_parent_id(params["parent_id"]),
      sort_order: parse_sort_order(params["sort_order"]),
      active: true,
      metadata: parse_metadata(params["metadata"])
    }

    case Ledger.create_dimension_value(attrs,
           tenant: tenant_id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, _value} ->
        {:noreply,
         socket
         |> put_flash(:success, "Value created successfully")
         |> assign(:show_create_form, false)
         |> assign(:create_form, to_form(default_create_params(), as: :value))
         |> load_values()}

      {:error, %Ash.Error.Invalid{} = error} ->
        {:noreply, put_flash(socket, :error, "Unable to create: #{Exception.message(error)}")}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Unable to create: #{inspect(error)}")}
    end
  end

  @impl true
  def handle_event("select_value", %{"id" => id}, socket) do
    value = Enum.find(socket.assigns.values, &(&1.id == id))

    socket =
      socket
      |> assign(:selected_value, value)
      |> assign(
        :page_title,
        if(value,
          do: "Dimension Value • #{value.label}",
          else: values_title(socket.assigns.definition)
        )
      )

    {:noreply, socket}
  end

  @impl true
  def handle_event("close_detail", _params, socket) do
    {:noreply,
     socket
     |> assign(:selected_value, nil)
     |> assign(:page_title, values_title(socket.assigns.definition))}
  end

  @impl true
  def handle_event("edit_value", %{"id" => id}, socket) do
    tenant_id = socket.assigns.tenant.id
    value = Ledger.get_dimension_value!(id, tenant: tenant_id)

    edit_params = %{
      "label" => value.label,
      "description" => value.description || "",
      "parent_id" => value.parent_id || "",
      "sort_order" => to_string(value.sort_order),
      "metadata" => encode_metadata(value.metadata)
    }

    {:noreply,
     socket
     |> assign(:editing, value)
     |> assign(:edit_form, to_form(edit_params, as: :value))}
  end

  @impl true
  def handle_event("cancel_edit", _params, socket) do
    {:noreply,
     socket
     |> assign(:editing, nil)
     |> assign(:edit_form, nil)}
  end

  @impl true
  def handle_event("update_value", %{"value" => params}, socket) do
    tenant_id = socket.assigns.tenant.id
    value = socket.assigns.editing

    attrs = %{
      label: params["label"],
      description: params["description"],
      parent_id: parse_parent_id(params["parent_id"]),
      sort_order: parse_sort_order(params["sort_order"]),
      metadata: parse_metadata(params["metadata"])
    }

    case Ledger.update_dimension_value(value, attrs,
           tenant: tenant_id,
           actor: socket.assigns[:actor]
         ) do
      {:ok, _value} ->
        {:noreply,
         socket
         |> put_flash(:success, "Value updated successfully")
         |> assign(:editing, nil)
         |> assign(:edit_form, nil)
         |> assign(:selected_value, nil)
         |> load_values()}

      {:error, %Ash.Error.Invalid{} = error} ->
        {:noreply, put_flash(socket, :error, "Unable to update: #{Exception.message(error)}")}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Unable to update: #{inspect(error)}")}
    end
  end

  @impl true
  def handle_event("toggle_active", %{"id" => id}, socket) do
    tenant_id = socket.assigns.tenant.id
    value = Ledger.get_dimension_value!(id, tenant: tenant_id)

    result =
      if value.active do
        Ledger.deactivate_dimension_value(value,
          tenant: tenant_id,
          actor: socket.assigns[:actor]
        )
      else
        Ledger.activate_dimension_value(value,
          tenant: tenant_id,
          actor: socket.assigns[:actor]
        )
      end

    case result do
      {:ok, updated} ->
        action = if updated.active, do: "activated", else: "deactivated"

        {:noreply,
         socket
         |> put_flash(:success, "Value \"#{updated.label}\" #{action}")
         |> assign(:selected_value, updated)
         |> load_values()}

      {:error, error} ->
        {:noreply, put_flash(socket, :error, "Unable to toggle: #{inspect(error)}")}
    end
  end

  @impl true
  def handle_event("confirm_delete", %{"id" => id}, socket) do
    tenant_id = socket.assigns.tenant.id
    value = Ledger.get_dimension_value!(id, tenant: tenant_id)
    {:noreply, assign(socket, :delete_confirmation, value)}
  end

  @impl true
  def handle_event("cancel_delete", _params, socket) do
    {:noreply, assign(socket, :delete_confirmation, nil)}
  end

  @impl true
  def handle_event("delete_value", _params, socket) do
    tenant_id = socket.assigns.tenant.id
    value = socket.assigns.delete_confirmation

    # Check if there are children
    children = Ledger.list_dimension_value_children!(value.id, tenant: tenant_id)

    if Enum.empty?(children) do
      case Ledger.destroy_dimension_value(value,
             tenant: tenant_id,
             actor: socket.assigns[:actor]
           ) do
        :ok ->
          {:noreply,
           socket
           |> put_flash(:success, "Value \"#{value.label}\" deleted")
           |> assign(:delete_confirmation, nil)
           |> assign(:selected_value, nil)
           |> load_values()}

        {:error, error} ->
          {:noreply, put_flash(socket, :error, "Unable to delete: #{inspect(error)}")}
      end
    else
      {:noreply,
       socket
       |> put_flash(
         :error,
         "Cannot delete value with #{length(children)} child value(s). Remove children first."
       )
       |> assign(:delete_confirmation, nil)}
    end
  end

  defp load_values(socket) do
    tenant_id = socket.assigns.tenant.id
    definition = socket.assigns.definition

    values =
      Ledger.list_dimension_values_for_definition!(definition.id, tenant: tenant_id)
      |> Enum.sort_by(&{&1.depth, &1.sort_order, &1.value})

    assign(socket, :values, values)
  end

  defp default_create_params do
    %{
      "value" => "",
      "label" => "",
      "description" => "",
      "parent_id" => "",
      "sort_order" => "0",
      "metadata" => ""
    }
  end

  defp parse_parent_id(""), do: nil
  defp parse_parent_id(nil), do: nil
  defp parse_parent_id(id) when is_binary(id), do: id

  defp parse_metadata(""), do: %{}
  defp parse_metadata(nil), do: %{}

  defp parse_metadata(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, map} when is_map(map) -> map
      _ -> %{}
    end
  end

  defp parse_metadata(map) when is_map(map), do: map
  defp parse_metadata(_), do: %{}

  defp encode_metadata(nil), do: ""
  defp encode_metadata(map) when map == %{}, do: ""
  defp encode_metadata(map) when is_map(map), do: Jason.encode!(map)
  defp encode_metadata(_), do: ""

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

  defp parent_options(values, exclude_id \\ nil) do
    values
    |> Enum.reject(fn v -> v.id == exclude_id end)
    |> Enum.map(fn v ->
      indent = String.duplicate("— ", v.depth)
      {"#{indent}#{v.label} (#{v.value})", v.id}
    end)
    |> then(&[{"(No parent - root level)", ""} | &1])
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app {assigns}>
      <div class="max-w-6xl mx-auto px-6 py-8 space-y-6" id="dimension-values">
      <div class="flex items-start justify-between gap-6">
        <div>
          <div class="flex items-center gap-2 mb-1">
            <.link
              navigate={"/dimensions/custom"}
              class="text-xs uppercase tracking-wide text-primary hover:underline"
            >
              Dimensions
            </.link>
            <span class="text-xs text-base-content/30">/</span>
            <span class="text-xs uppercase tracking-wide text-base-content/50">Values</span>
          </div>
          <h1 class="text-3xl font-semibold text-base-content mt-1">{@definition.label}</h1>
          <p class="text-sm text-base-content/60 mt-2">
            Manage allowed values for the <code class="font-mono bg-base-200 px-1 rounded">{@definition.key}</code> dimension.
            <%= if @definition.description do %>
              {@definition.description}
            <% end %>
          </p>
        </div>

        <div class="flex items-center gap-3">
          <.link
            navigate={"/dimensions/custom"}
            class="px-4 py-2 text-sm font-medium text-base-content bg-base-200 hover:bg-base-300 rounded-full transition-colors"
          >
            Back to Dimensions
          </.link>
          <button
            phx-click="toggle_create_form"
            class="px-4 py-2 text-sm font-medium text-white bg-primary hover:bg-primary/90 rounded-full transition-colors"
            id="toggle-create-value-btn"
          >
            <%= if @show_create_form, do: "Cancel", else: "New Value" %>
          </button>
        </div>
      </div>

      <%= if @show_create_form do %>
        <.create_form form={@create_form} values={@values} />
      <% end %>

      <div class="relative flex gap-4 min-h-[520px]">
        <div class={[
          "bg-base-100 border border-neutral rounded-lg overflow-hidden transition-all",
          @selected_value && "lg:w-1/2",
          !@selected_value && "w-full"
        ]}>
          <div class="px-6 py-4 border-b border-neutral flex items-center justify-between">
            <h2 class="text-base font-semibold text-base-content">Values</h2>
            <div class="text-sm text-base-content/60">{length(@values)} total</div>
          </div>

          <%= if @values == [] do %>
            <div class="p-8 text-center">
              <.icon name="hero-tag" class="size-12 mx-auto text-base-content/30 mb-4" />
              <p class="text-sm text-base-content/60">
                No values defined yet. Create values to constrain this dimension to a specific set.
              </p>
            </div>
          <% else %>
            <table class="w-full" id="values-table">
              <thead class="bg-base-200">
                <tr class="text-left text-xs font-medium text-base-content/60 uppercase">
                  <th class="px-6 py-3">Value</th>
                  <th class="px-6 py-3">Label</th>
                  <th class="px-6 py-3">Hierarchy</th>
                  <th class="px-6 py-3">Status</th>
                </tr>
              </thead>
              <tbody>
                <%= for value <- @values do %>
                  <%= if @editing && @editing.id == value.id do %>
                    <.edit_row value={value} form={@edit_form} all_values={@values} />
                  <% else %>
                    <.value_row
                      value={value}
                      selected={@selected_value && @selected_value.id == value.id}
                    />
                  <% end %>
                <% end %>
              </tbody>
            </table>
          <% end %>
        </div>

        <%= if @selected_value do %>
          <DetailPane.detail_pane
            id="dimension-value-detail-pane"
            title={@selected_value.label}
            breadcrumbs={[
              {"Dimensions", "/dimensions/custom"},
              {@definition.label, "/dimensions/custom/#{@definition.id}/values"}
            ]}
          >
            <:actions>
              <button
                type="button"
                phx-click="edit_value"
                phx-value-id={@selected_value.id}
                class="btn btn-ghost btn-sm"
                id={"edit-value-#{@selected_value.id}"}
              >
                <.icon name="hero-pencil" class="size-4" /> Edit
              </button>
              <button
                type="button"
                phx-click="toggle_active"
                phx-value-id={@selected_value.id}
                class="btn btn-ghost btn-sm"
                id={"toggle-value-#{@selected_value.id}"}
              >
                {if @selected_value.active, do: "Deactivate", else: "Activate"}
              </button>
              <button
                type="button"
                phx-click="confirm_delete"
                phx-value-id={@selected_value.id}
                class="btn btn-ghost btn-sm text-error"
                id={"delete-value-#{@selected_value.id}"}
              >
                <.icon name="hero-trash" class="size-4" /> Delete
              </button>
            </:actions>

            <.value_detail value={@selected_value} />
          </DetailPane.detail_pane>
        <% end %>
      </div>

      <.confirm_dialog
        :if={@delete_confirmation}
        title="Delete Value"
        on_cancel="cancel_delete"
        on_confirm="delete_value"
        confirm_label="Delete"
        dangerous={true}
        id="delete-value-confirmation-modal"
        confirm_id="confirm-delete-value-btn"
      >
        <p class="text-sm text-base-content/80">
          Are you sure you want to delete the value <strong>"{@delete_confirmation.label}"</strong> ({@delete_confirmation.value})?
        </p>
        <p class="text-sm text-base-content/60 mt-2">
          This action cannot be undone. If this value has child values,
          you must remove them first.
        </p>
      </.confirm_dialog>
      </div>
    </Layouts.app>
    """
  end

  defp create_form(assigns) do
    ~H"""
    <div class="bg-base-100 border border-neutral rounded-lg p-6 space-y-4" id="create-value-form">
      <div>
        <h2 class="text-base font-semibold text-base-content">Create Value</h2>
        <p class="text-xs text-base-content/60 mt-1">
          Define a new allowed value. Values can be organized into hierarchies using parent references.
        </p>
      </div>

      <.form for={@form} id="value-create-form" phx-submit="create_value">
        <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
          <div>
            <.input
              field={@form[:value]}
              type="text"
              label="Value"
              placeholder="e.g., us_west"
              required
              id="value-create-value"
            />
            <p class="text-xs text-base-content/50 mt-1">
              The stored value (used in data)
            </p>
          </div>
          <.input
            field={@form[:label]}
            type="text"
            label="Display Label"
            placeholder="e.g., US West Region"
            required
            id="value-create-label"
          />
        </div>

        <div class="mt-4">
          <.input
            field={@form[:description]}
            type="textarea"
            label="Description"
            placeholder="Optional description..."
            id="value-create-description"
          />
        </div>

        <div class="grid grid-cols-1 md:grid-cols-2 gap-4 mt-4">
          <div>
            <label class="block text-sm font-medium text-base-content mb-1">Parent Value</label>
            <select
              name="value[parent_id]"
              class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 text-base-content"
              id="value-create-parent"
            >
              <%= for {label, id} <- parent_options(@values) do %>
                <option value={id}>{label}</option>
              <% end %>
            </select>
            <p class="text-xs text-base-content/50 mt-1">
              Creates a hierarchy for rollup reports
            </p>
          </div>
          <.input
            field={@form[:sort_order]}
            type="number"
            label="Sort Order"
            id="value-create-sort-order"
          />
        </div>

        <div class="mt-4">
          <.input
            field={@form[:metadata]}
            type="textarea"
            label="Metadata (JSON)"
            placeholder='{"timezone": "America/Los_Angeles"}'
            id="value-create-metadata"
          />
          <p class="text-xs text-base-content/50 mt-1">
            Optional JSON for integration mappings or additional context
          </p>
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
            id="value-create-submit"
          >
            Create Value
          </button>
        </div>
      </.form>
    </div>
    """
  end

  attr(:value, :map, required: true)
  attr(:selected, :boolean, default: false)

  defp value_row(assigns) do
    ~H"""
    <tr
      class={[
        "border-b border-neutral last:border-b-0 cursor-pointer transition-colors",
        @selected && "bg-primary/10",
        !@selected && "hover:bg-base-200/50"
      ]}
      id={"value-row-#{@value.id}"}
      phx-click="select_value"
      phx-value-id={@value.id}
    >
      <td class="px-6 py-3 text-sm font-mono">
        <span style={"padding-left: #{@value.depth * 1.5}rem"}>
          <%= if @value.depth > 0 do %>
            <span class="text-base-content/30 mr-1">└</span>
          <% end %>
          {@value.value}
        </span>
      </td>
      <td class="px-6 py-3 text-sm">{@value.label}</td>
      <td class="px-6 py-3 text-sm">
        <%= if @value.path && length(@value.path) > 1 do %>
          <span class="text-base-content/60 font-mono text-xs">
            {Enum.join(@value.path, " → ")}
          </span>
        <% else %>
          <span class="text-base-content/40">Root</span>
        <% end %>
      </td>
      <td class="px-6 py-3">
        <span class={[
          "inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium",
          if(@value.active,
            do: "bg-success/15 text-success",
            else: "bg-base-300 text-base-content/60"
          )
        ]}>
          {if @value.active, do: "Active", else: "Inactive"}
        </span>
      </td>
    </tr>
    """
  end

  attr(:value, :map, required: true)

  defp value_detail(assigns) do
    ~H"""
    <div class="p-6 space-y-6">
      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-4">Value Details</h3>
        <dl class="grid grid-cols-2 gap-4 text-sm">
          <div>
            <dt class="text-base-content/60">Label</dt>
            <dd class="font-medium text-base-content">{@value.label}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Value</dt>
            <dd class="font-medium text-base-content">{@value.value}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Status</dt>
            <dd class="mt-1">
              <span class={[
                "inline-flex items-center px-2 py-0.5 rounded-full text-xs font-medium",
                if(@value.active,
                  do: "bg-success/15 text-success",
                  else: "bg-base-300 text-base-content/60"
                )
              ]}>
                {if @value.active, do: "Active", else: "Inactive"}
              </span>
            </dd>
          </div>
          <div>
            <dt class="text-base-content/60">Sort Order</dt>
            <dd class="font-medium text-base-content">{@value.sort_order}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Depth</dt>
            <dd class="font-medium text-base-content">{@value.depth}</dd>
          </div>
          <div>
            <dt class="text-base-content/60">Parent ID</dt>
            <dd class="truncate text-base-content" title={@value.parent_id || ""}>
              {@value.parent_id || "-"}
            </dd>
          </div>
        </dl>
      </div>

      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-3">Hierarchy</h3>
        <%= if @value.path && length(@value.path) > 1 do %>
          <p class="text-sm text-base-content">{Enum.join(@value.path, " -> ")}</p>
        <% else %>
          <p class="text-sm text-base-content/50">Root value</p>
        <% end %>
      </div>

      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-3">Description</h3>
        <p class="text-sm text-base-content">{@value.description || "-"}</p>
      </div>

      <div class="bg-base-200/30 rounded-lg border border-neutral p-4">
        <h3 class="text-sm font-medium text-base-content mb-3">Metadata</h3>
        <%= if @value.metadata && @value.metadata != %{} do %>
          <pre class="text-xs font-mono bg-base-100 rounded-lg border border-neutral p-3 overflow-x-auto">{Jason.encode!(@value.metadata, pretty: true)}</pre>
        <% else %>
          <p class="text-sm text-base-content/50">No metadata.</p>
        <% end %>
      </div>
    </div>
    """
  end

  defp edit_row(assigns) do
    ~H"""
    <tr class="border-b border-neutral bg-primary/5" id={"value-edit-row-#{@value.id}"}>
      <td colspan="5" class="px-6 py-4">
        <.form for={@form} id="value-edit-form" phx-submit="update_value">
          <div class="space-y-4">
            <div class="grid grid-cols-1 md:grid-cols-3 gap-4">
              <div>
                <label class="block text-sm font-medium text-base-content mb-1">Value</label>
                <div class="px-3 py-2 text-sm font-mono bg-base-200 rounded-lg text-base-content/60">
                  {@value.value}
                </div>
                <p class="text-xs text-base-content/50 mt-1">
                  Value cannot be changed after creation
                </p>
              </div>
              <.input
                field={@form[:label]}
                type="text"
                label="Display Label"
                required
                id="value-edit-label"
              />
              <.input
                field={@form[:sort_order]}
                type="number"
                label="Sort Order"
                id="value-edit-sort-order"
              />
            </div>

            <.input
              field={@form[:description]}
              type="textarea"
              label="Description"
              id="value-edit-description"
            />

            <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
              <div>
                <label class="block text-sm font-medium text-base-content mb-1">Parent Value</label>
                <select
                  name="value[parent_id]"
                  class="w-full px-3 py-2 text-sm border border-neutral rounded-lg bg-base-100 text-base-content"
                  id="value-edit-parent"
                >
                  <%= for {label, id} <- parent_options(@all_values, @value.id) do %>
                    <option value={id} selected={@form.params["parent_id"] == id or (is_nil(@form.params["parent_id"]) and id == "")}>
                      {label}
                    </option>
                  <% end %>
                </select>
              </div>
            </div>

            <.input
              field={@form[:metadata]}
              type="textarea"
              label="Metadata (JSON)"
              id="value-edit-metadata"
            />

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
                id="value-edit-submit"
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

  defp values_title(%{label: label}) when is_binary(label), do: "Dimension Values • #{label}"
  defp values_title(_definition), do: "Dimension Values"
end
