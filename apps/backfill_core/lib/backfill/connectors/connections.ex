# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.Connections do
  @moduledoc """
  Tenant connection management for explicitly registered native connectors.

  Settings, encrypted secrets and schedules change in one transaction. Connection
  and provider identities cannot be edited after creation. Web/API callers must
  supply their actor; trusted operator calls may omit it.
  """
  require Ash.Query

  alias Backfill.Actor
  alias Backfill.Checks.HasPermission
  alias Backfill.Connectors.{Registry, Schedules}
  alias Backfill.Domains.Platform
  alias Backfill.Repo
  alias Backfill.Resources.{TenantConnection, TenantSecret}
  alias Backfill.Secrets
  alias Crontab.CronExpression.Parser

  def list(tenant_id, opts \\ []) do
    with {:ok, registrations} <- Registry.configured() do
      keys = Map.keys(registrations)

      query =
        TenantConnection
        |> Ash.Query.filter(
          connector in ^keys and
            fragment("COALESCE(?->>'nativeArchived', 'false') <> 'true'", config)
        )
        |> Ash.Query.sort(label: :asc)

      Platform.list_connections(Keyword.put(ash_opts(tenant_id, opts), :query, query))
    end
  end

  def get(tenant_id, id, opts \\ []) do
    with {:ok, %TenantConnection{} = connection} <-
           Platform.get_connection(id, ash_opts(tenant_id, opts)),
         {:ok, registrations} <- Registry.configured(),
         {:ok, _registration} <- Registry.fetch(registrations, connection.connector) do
      {:ok, connection}
    else
      {:ok, nil} -> {:error, :not_found}
      {:error, _reason} = error -> error
    end
  end

  def create(tenant_id, connector_key, params, opts \\ []) do
    transaction(tenant_id, opts, fn ->
      with {:ok, registrations} <- Registry.configured(),
           {:ok, registration} <- Registry.fetch(registrations, connector_key),
           {:ok, attrs, secret_values} <- attributes(registration, params, nil),
           :ok <- Repo.advisory_xact_lock(tenant_id, "#{connector_key}:#{attrs.connection_id}"),
           {:ok, connection} <- Platform.create_connection(attrs, ash_opts(tenant_id, opts)),
           :ok <- store_secrets(connection, secret_values, opts),
           :ok <- require_credentials(connection, registration, opts),
           {:ok, _summary} <- Schedules.reconcile(connection, opts) do
        {:ok, connection}
      end
    end)
  end

  def update(tenant_id, id, params, opts \\ []) do
    transaction(tenant_id, opts, fn ->
      with {:ok, connection} <- locked_connection(tenant_id, id, opts),
           {:ok, registrations} <- Registry.configured(),
           {:ok, registration} <- Registry.fetch(registrations, connection.connector),
           {:ok, attrs, secret_values} <- attributes(registration, params, connection),
           {:ok, _cancelled} <-
             cancel_rotated_imports(connection, secret_values, opts),
           {:ok, updated} <-
             Platform.update_connection(connection, attrs, ash_opts(tenant_id, opts)),
           :ok <- store_secrets(updated, secret_values, opts),
           :ok <- require_credentials(updated, registration, opts),
           {:ok, _summary} <- Schedules.reconcile(updated, opts) do
        {:ok, updated}
      end
    end)
  end

  def delete(tenant_id, id, opts \\ []) do
    transaction(tenant_id, opts, fn ->
      with {:ok, connection} <- locked_connection(tenant_id, id, opts),
           {:ok, _summary} <- Schedules.cancel(connection, opts),
           {:ok, secrets} <- connection_secrets(connection, opts),
           :ok <- revoke_secrets(secrets, opts) do
        Platform.update_connection(
          connection,
          %{enabled: false, config: Map.put(connection.config, "nativeArchived", true)},
          ash_opts(tenant_id, opts)
        )
      end
    end)
  end

  def secret_names(connection, opts \\ []) do
    with {:ok, secrets} <- connection_secrets(connection, opts) do
      {:ok, Enum.map(secrets, & &1.name)}
    end
  end

  def stream_settings(descriptor, submitted) when is_map(submitted) do
    keys = Enum.map(descriptor.streams, & &1.key)

    if Enum.all?(Map.keys(submitted), &(&1 in keys)) do
      reduce_stream_settings(descriptor.streams, submitted)
    else
      {:error, "Unknown import stream."}
    end
  end

  def stream_settings(_descriptor, _submitted), do: {:error, "Invalid stream settings."}

  defp reduce_stream_settings(streams, submitted) do
    Enum.reduce_while(streams, {:ok, %{}}, fn stream, {:ok, acc} ->
      case stream_values(stream, Map.get(submitted, stream.key, %{})) do
        {:ok, values} -> {:cont, {:ok, Map.put(acc, stream.key, values)}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp stream_values(stream, values) when is_map(values) do
    enabled = Map.get(values, "enabled", stream.default_enabled?)
    schedule = Map.get(values, "schedule", stream.schedule) || ""

    with true <- is_boolean(enabled) and is_binary(schedule),
         true <- schedule == "" or match?({:ok, _}, Parser.parse(schedule)) do
      {:ok, %{"enabled" => enabled, "schedule" => schedule}}
    else
      _invalid -> {:error, "Stream settings require an enabled flag and valid cron schedule."}
    end
  end

  defp stream_values(_stream, _values), do: {:error, "Invalid stream settings."}

  defp locked_connection(tenant_id, id, opts) do
    with {:ok, connection} <- get(tenant_id, id, opts),
         :ok <-
           Repo.advisory_xact_lock(
             tenant_id,
             "#{connection.connector}:#{connection.connection_id}"
           ) do
      get(tenant_id, id, opts)
    end
  end

  defp attributes(registration, params, connection) when is_map(params) do
    descriptor = registration.descriptor
    settings = Map.get(params, "settings", %{})
    secrets = Map.get(params, "secrets", %{})
    label = Map.get(params, "label", "")
    enabled = Map.get(params, "enabled", true)

    identity =
      if connection,
        do: connection.connection_id,
        else: Map.get(params, "connection_id", "primary")

    with true <- is_binary(label) and String.trim(label) != "" and byte_size(label) <= 255,
         true <- is_binary(identity) and byte_size(identity) in 1..255 and is_boolean(enabled),
         true <- valid_secrets?(secrets, descriptor.secret_names),
         :ok <- Registry.validate_settings(registration, settings),
         {:ok, streams} <- stream_settings(descriptor, Map.get(params, "streams", %{})) do
      secret_values = Map.reject(secrets, fn {_key, value} -> String.trim(value) == "" end)

      attrs =
        build_attributes(
          connection,
          descriptor,
          identity,
          label,
          enabled,
          settings,
          streams,
          secret_values
        )

      {:ok, attrs, secret_values}
    else
      false -> {:error, "Invalid connection fields or undeclared credentials."}
      {:error, _reason} = error -> error
    end
  end

  defp attributes(_registration, _params, _connection),
    do: {:error, "Invalid connection settings."}

  defp build_attributes(
         connection,
         descriptor,
         identity,
         label,
         enabled,
         settings,
         streams,
         secret_values
       ) do
    config = if connection, do: connection.config, else: %{}
    config = if enabled, do: Map.delete(config, "nativeArchived"), else: config

    config =
      if map_size(secret_values) > 0,
        do: Map.put(config, "nativeCredentialRevision", Ecto.UUID.generate()),
        else: config

    secret_ref = if connection, do: connection.secret_ref, else: nil

    attrs = %{
      label: String.trim(label),
      enabled: enabled,
      config: Map.put(config, "settings", settings),
      sync_settings: streams,
      secret_ref: secret_ref || Ecto.UUID.generate()
    }

    attrs =
      if connection,
        do: attrs,
        else: Map.merge(attrs, %{connector: descriptor.key, connection_id: identity})

    attrs
  end

  defp cancel_rotated_imports(_connection, values, _opts) when map_size(values) == 0, do: {:ok, 0}

  defp cancel_rotated_imports(connection, _values, opts),
    do: Schedules.cancel(connection, opts)

  defp valid_secrets?(secrets, names) when is_map(secrets),
    do:
      Enum.all?(secrets, fn {key, value} ->
        key in names and is_binary(value) and byte_size(value) <= 16_384
      end)

  defp valid_secrets?(_secrets, _names), do: false

  defp store_secrets(connection, values, opts) do
    opts = Keyword.put(opts, :authorize?, Keyword.has_key?(opts, :actor))

    with {:ok, existing} <- connection_secrets(connection, opts) do
      persist_secrets(connection, values, existing, opts)
    end
  end

  defp persist_secrets(connection, values, existing, opts) do
    Enum.reduce_while(values, :ok, fn {name, value}, :ok ->
      result =
        case Enum.find(existing, &(&1.name == name)) do
          nil ->
            Secrets.create_secret(
              %{
                tenant_id: connection.tenant_id,
                connector: connection.connector,
                ref: connection.secret_ref,
                name: name,
                encrypted_value: value
              },
              opts
            )

          secret ->
            Secrets.update_secret(
              secret,
              %{encrypted_value: value, rotated_at: DateTime.utc_now()},
              opts
            )
        end

      case result do
        {:ok, _secret} -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp require_credentials(%{enabled: false}, _registration, _opts), do: :ok

  defp require_credentials(connection, registration, opts) do
    with {:ok, names} <- secret_names(connection, opts) do
      if Enum.all?(registration.descriptor.secret_names, &(&1 in names)),
        do: :ok,
        else: {:error, "Save the required connector credentials before enabling imports."}
    end
  end

  defp connection_secrets(%{secret_ref: nil}, _opts), do: {:ok, []}

  defp connection_secrets(connection, opts) do
    query =
      TenantSecret
      |> Ash.Query.filter(
        ref == ^connection.secret_ref and connector == ^connection.connector and
          is_nil(revoked_at)
      )

    Platform.list_secrets(Keyword.put(ash_opts(connection.tenant_id, opts), :query, query))
  end

  defp revoke_secrets(secrets, opts) do
    opts = Keyword.put(opts, :authorize?, Keyword.has_key?(opts, :actor))

    Enum.reduce_while(secrets, :ok, fn secret, :ok ->
      case Secrets.update_secret(secret, %{revoked_at: DateTime.utc_now()}, opts) do
        {:ok, _secret} -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp transaction(tenant_id, opts, operation) do
    allowed? =
      not Keyword.has_key?(opts, :actor) or
        (HasPermission.match?(opts[:actor], nil, permission: "connectors:write") and
           match?(%Actor{tenant: %{id: id}} when id == tenant_id, opts[:actor]))

    if allowed? do
      persist_transaction(tenant_id, operation)
    else
      {:error, "Connector write permission is required."}
    end
  end

  defp persist_transaction(tenant_id, operation) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant_id)

      case operation.() do
        {:ok, result} -> result
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp ash_opts(tenant_id, opts) do
    if Keyword.has_key?(opts, :actor),
      do: [tenant: tenant_id, actor: opts[:actor]],
      else: [tenant: tenant_id, authorize?: false]
  end
end
