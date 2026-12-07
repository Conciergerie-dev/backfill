# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.ConnectorSetupLive do
  @moduledoc "Host-rendered settings and credentials for registered native connectors."
  use BackfillWeb, :live_view

  alias Backfill.Connectors.{Connections, Imports, Registry, Schedules}

  @impl true
  def mount(_params, _session, socket) do
    tenant_user = socket.assigns[:current_tenant_user]

    socket =
      assign(socket,
        current_page: :connectors,
        page_title: "Connector Setup",
        loading?: true,
        connection: nil,
        descriptor: nil,
        form: to_form(%{}, as: :setup),
        settings_form: to_form(%{}, as: "setup[settings]"),
        fields: [],
        stream_forms: [],
        secret_names: [],
        options: %{},
        error: nil
      )

    if tenant_user && tenant_user.role == :admin,
      do: {:ok, socket, layout: false},
      else: {:ok, push_navigate(socket, to: ~p"/")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    if connected?(socket), do: {:noreply, load_setup(socket, params)}, else: {:noreply, socket}
  end

  @impl true
  def handle_event("save_setup", %{"setup" => params}, socket) do
    case form_values(params, socket.assigns.descriptor) do
      {:ok, values} -> save_setup(socket, values)
      {:error, _reason} -> {:noreply, put_flash(socket, :error, "Invalid connector settings.")}
    end
  end

  def handle_event("test_connection", _params, socket) do
    tenant_id = socket.assigns.selected_tenant.id
    actor = socket.assigns.actor
    connection = socket.assigns.connection

    if connection do
      {:noreply,
       start_async(socket, :test_connection, fn ->
         Imports.test_connection(tenant_id, connection.id, actor: actor)
       end)}
    else
      {:noreply, put_flash(socket, :error, "Save the connection before testing it.")}
    end
  end

  def handle_event("load_options", %{"field" => field}, socket) do
    tenant_id = socket.assigns.selected_tenant.id
    actor = socket.assigns.actor
    connection = socket.assigns.connection
    property = Map.get(socket.assigns.descriptor.settings_schema, "properties", %{})[field] || %{}

    if connection && property["x-options"] == true do
      {:noreply,
       start_async(socket, {:options, field}, fn ->
         Imports.discover_options(tenant_id, connection.id, field, %{}, actor: actor)
       end)}
    else
      {:noreply, put_flash(socket, :error, "Save the connection before loading account options.")}
    end
  end

  def handle_event("delete_connection", _params, socket) do
    connection = socket.assigns.connection

    case connection &&
           Connections.delete(socket.assigns.selected_tenant.id, connection.id,
             actor: socket.assigns.actor
           ) do
      {:ok, _connection} ->
        {:noreply,
         socket
         |> put_flash(:info, "Connector disconnected")
         |> push_navigate(to: ~p"/connectors")}

      _error ->
        {:noreply, put_flash(socket, :error, "Unable to remove this connector.")}
    end
  end

  @impl true
  def handle_async(:test_connection, {:ok, {:ok, _result}}, socket),
    do: {:noreply, put_flash(socket, :info, "Connection successful")}

  def handle_async(:test_connection, _result, socket),
    do:
      {:noreply,
       put_flash(
         socket,
         :error,
         "Connection test failed. Check the saved credentials and provider access."
       )}

  def handle_async({:options, field}, {:ok, {:ok, options}}, socket),
    do: {:noreply, assign(socket, :options, Map.put(socket.assigns.options, field, options))}

  def handle_async({:options, _field}, _result, socket),
    do: {:noreply, put_flash(socket, :error, "Unable to load account options.")}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app {assigns}>
      <div class="max-w-3xl mx-auto px-4 py-8 space-y-6">
        <.link navigate={~p"/connectors"} class="link">Back to connectors</.link>
        <p :if={@loading?} id="connector-loading">Loading connector…</p>
        <p :if={@error} id="connector-error" role="alert">{@error}</p>
        <div :if={@descriptor && !@loading?}>
          <h1 id="connector-setup-title" class="text-2xl font-semibold">Configure {@descriptor.name}</h1>
          <.form for={@form} id="connector-settings-form" phx-submit="save_setup" class="space-y-6 mt-6">
            <.input field={@form[:label]} value={@form[:label].value} id="setup_label" label="Connection name" required />
            <.input :if={!@connection} field={@form[:connection_id]} value={@form[:connection_id].value} id="setup_connection_id" label="Connection ID" required />
            <.input field={@form[:enabled]} value={@form[:enabled].value} type="checkbox" label="Enable this connection" />
            <fieldset :if={@descriptor.secret_names != []} class="space-y-4">
              <legend class="font-semibold">Credentials</legend>
              <div :for={name <- @descriptor.secret_names}>
                <.input type="password" name={"setup[secrets][#{name}]"} id={"setup_secret_#{name}"} value="" label={secret_label(name)} autocomplete="new-password" />
                <p :if={name in @secret_names} class="text-sm text-base-content/60">Saved. Leave blank to keep the current credential.</p>
              </div>
            </fieldset>
            <fieldset class="space-y-4">
              <legend class="font-semibold">Import settings</legend>
              <div :for={field <- @fields}>
                <.input field={@settings_form[field.key]} value={@settings_form[field.key].value} id={"setup_setting_#{field.key}"} type={field.type} label={field.label} options={field.options} step={field.step} />
                <p :if={field.description} class="text-sm text-base-content/60">{field.description}</p>
                <div :if={field.discover?} class="mt-2 space-y-2">
                  <button type="button" phx-click="load_options" phx-value-field={field.key} id={"load-options-#{field.key}"} class="btn btn-sm btn-outline">Load available accounts</button>
                  <ul :if={Map.has_key?(@options, field.key)} id={"options-#{field.key}"} class="text-sm">
                    <li :for={option <- @options[field.key]}>{option.label}: <code>{option.id}</code></li>
                  </ul>
                  <p :if={Map.get(@options, field.key) == []} class="text-sm">No accounts available.</p>
                </div>
              </div>
            </fieldset>
            <fieldset class="space-y-4">
              <legend class="font-semibold">Sync streams</legend>
              <div :for={stream <- @stream_forms} class="border border-base-300 rounded p-4 space-y-2">
                <.input field={stream.form[:enabled]} value={stream.form[:enabled].value} type="checkbox" label={stream.label} id={"stream-#{stream.key}-enabled"} />
                <.input field={stream.form[:schedule]} value={stream.form[:schedule].value} label="Schedule (UTC cron)" id={"stream-#{stream.key}-schedule"} placeholder="Leave blank for manual imports" />
              </div>
            </fieldset>
            <button class="btn btn-primary" type="submit">Save settings</button>
          </.form>
          <div :if={@connection} class="flex gap-3 mt-6">
            <button class="btn btn-outline" id="test-connection" phx-click="test_connection">Test connection</button>
            <.link navigate={~p"/connectors/diagnostics/#{@connection.id}"} class="btn btn-outline">Import history</.link>
            <button class="btn btn-outline btn-error" id="delete-connection" phx-click="delete_connection" data-confirm="Disconnect this connection and revoke its credentials? Imported records and history will remain.">Disconnect</button>
          </div>
        </div>
      </div>
    </Layouts.app>
    """
  end

  defp save_setup(socket, params) do
    tenant_id = socket.assigns.selected_tenant.id
    opts = [actor: socket.assigns.actor]

    result =
      case socket.assigns.connection do
        nil -> Connections.create(tenant_id, socket.assigns.descriptor.key, params, opts)
        connection -> Connections.update(tenant_id, connection.id, params, opts)
      end

    case result do
      {:ok, connection} ->
        {:noreply,
         socket
         |> put_flash(:info, "Connector settings saved")
         |> push_patch(to: ~p"/connectors/#{connection.id}/edit")}

      {:error, _reason} ->
        {:noreply,
         socket
         |> put_flash(
           :error,
           "Unable to save. Check settings, required credentials and schedules."
         )
         |> assign_form(Map.delete(params, "secrets"))}
    end
  end

  defp load_setup(socket, params) do
    tenant_id = socket.assigns.selected_tenant.id
    opts = [actor: socket.assigns.actor]

    found =
      case params do
        %{"id" => id} -> Connections.get(tenant_id, id, opts)
        %{"connector" => _key} -> {:ok, nil}
      end

    with {:ok, connection} <- found,
         {:ok, registrations} <- Registry.configured(),
         {:ok, registration} <-
           Registry.fetch(
             registrations,
             if(connection, do: connection.connector, else: params["connector"])
           ),
         {:ok, names} <-
           if(connection, do: Connections.secret_names(connection, opts), else: {:ok, []}) do
      descriptor = registration.descriptor
      values = connection_values(connection, descriptor)

      socket
      |> assign(
        loading?: false,
        descriptor: descriptor,
        connection: connection,
        secret_names: names,
        options: %{},
        error: nil
      )
      |> assign_form(values)
    else
      _error ->
        assign(socket,
          loading?: false,
          descriptor: nil,
          connection: nil,
          secret_names: [],
          options: %{},
          error: "Connector not found or unavailable in this release."
        )
    end
  end

  defp connection_values(nil, descriptor) do
    %{
      "label" => "#{descriptor.name} primary",
      "connection_id" => "primary",
      "enabled" => true,
      "settings" => %{},
      "streams" => %{}
    }
  end

  defp connection_values(connection, _descriptor) do
    %{
      "label" => connection.label,
      "connection_id" => connection.connection_id,
      "enabled" => connection.enabled,
      "settings" => Map.get(connection.config, "settings", %{}),
      "streams" => connection.sync_settings
    }
  end

  defp assign_form(socket, values) do
    descriptor = socket.assigns.descriptor

    fields = settings_fields(descriptor)

    settings =
      Map.new(Map.get(values, "settings", %{}), fn {key, value} ->
        {key, if(is_map(value) or is_list(value), do: Jason.encode!(value), else: value)}
      end)

    streams = Map.get(values, "streams", %{})

    stream_forms =
      Enum.map(descriptor.streams, fn stream ->
        configured = Map.get(streams, stream.key, %{})

        data = %{
          "enabled" => Map.get(configured, "enabled", stream.default_enabled?),
          "schedule" => Schedules.stream_schedule(stream, configured) || ""
        }

        %{
          key: stream.key,
          label: stream.label,
          form: to_form(data, as: "setup[streams][#{stream.key}]")
        }
      end)

    assign(socket,
      form: to_form(values, as: :setup),
      settings_form: to_form(settings, as: "setup[settings]"),
      fields: fields,
      stream_forms: stream_forms
    )
  end

  defp settings_fields(descriptor) do
    Enum.map(Map.get(descriptor.settings_schema, "properties", %{}), fn {key, schema} ->
      %{
        key: key,
        label: schema["title"] || Phoenix.Naming.humanize(key),
        type: setting_input_type(schema),
        description: schema["description"],
        options: schema["enum"] || [],
        discover?: schema["x-options"] == true,
        step: if(schema["type"] == "integer", do: "1", else: "any")
      }
    end)
    |> Enum.sort_by(& &1.key)
  end

  defp setting_input_type(schema) do
    case schema do
      %{"enum" => _} -> "select"
      %{"type" => "boolean"} -> "checkbox"
      %{"format" => "date"} -> "date"
      %{"x-input" => "date"} -> "date"
      %{"type" => number} when number in ["number", "integer"] -> "number"
      %{"type" => nested} when nested in ["object", "array"] -> "textarea"
      _ -> "text"
    end
  end

  defp form_values(params, descriptor) when is_map(params) and is_map(descriptor) do
    settings = Map.get(params, "settings", %{})
    streams = Map.get(params, "streams", %{})

    if is_map(settings) and is_map(streams) and
         Enum.all?(streams, fn {_key, value} -> is_map(value) end) do
      {:ok, cast_form_values(params, descriptor, settings, streams)}
    else
      {:error, :invalid_settings}
    end
  end

  defp form_values(_params, _descriptor), do: {:error, :invalid_settings}

  defp cast_form_values(params, descriptor, settings, streams) do
    properties = Map.get(descriptor.settings_schema, "properties", %{})

    settings =
      Map.new(settings, fn {key, value} -> {key, setting_value(value, properties[key] || %{})} end)

    streams =
      Map.new(streams, fn {key, value} ->
        {key, Map.update(value, "enabled", false, &(&1 in [true, "true", "on"]))}
      end)

    params
    |> Map.put("enabled", params["enabled"] in [true, "true", "on"])
    |> Map.put("settings", settings)
    |> Map.put("streams", streams)
  end

  defp setting_value(value, %{"type" => "boolean"}), do: value in [true, "true", "on"]

  defp setting_value(value, %{"type" => type})
       when type in ["integer", "number", "object", "array"] and is_binary(value) do
    case Jason.decode(value) do
      {:ok, decoded} -> decoded
      _invalid -> value
    end
  end

  defp setting_value(value, _schema), do: value
  defp secret_label("api_token"), do: "API token"
  defp secret_label(name), do: Phoenix.Naming.humanize(name)
end
