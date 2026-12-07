# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ConfigHelper do
  @moduledoc """
  Helper module for handling connector configuration with automatic secret separation.

  This module implements the two-tier storage pattern:
  - Non-sensitive fields → stored in `tenant_connections.config` (JSONB)
  - Sensitive fields (type: :password) → stored in `tenant_secrets` table (encrypted)

  ## Usage

      schema = connector_module.connection_schema()
      attrs = %{
        connection_id: "main",
        label: "Production Stripe",
        webhook_secret: "whsec_abc123"  # password field
      }

      {:ok, connection} = ConfigHelper.create_connection_with_secrets(
        tenant,
        :stripe,
        attrs,
        schema
      )

      # Result:
      # connection.config = %{"connection_id" => "main", "label" => "Production Stripe"}
      # connection.secret_ref = UUID pointing to encrypted secrets
      # tenant_secrets table contains encrypted "webhook_secret" with same ref
  """

  alias Backfill.Domains.Platform
  alias Backfill.Resources.TenantConnection
  alias Backfill.Secrets

  @doc """
  Splits configuration attributes into config and secrets based on field types.

  Password fields (type: :password) are separated into the secrets map,
  while all other fields remain in the config map.

  ## Examples

      schema = [
        %{key: :api_key, type: :password},
        %{key: :shop_domain, type: :url}
      ]

      attrs = %{
        api_key: "secret123",
        shop_domain: "mystore.myshopify.com"
      }

      {config, secrets} = split_config_and_secrets(attrs, schema)
      # config = %{shop_domain: "mystore.myshopify.com"}
      # secrets = %{api_key: "secret123"}
  """
  @spec split_config_and_secrets(map(), list()) :: {map(), map()}
  def split_config_and_secrets(attrs, schema) do
    secret_fields =
      schema
      |> Enum.filter(fn field ->
        field.type == :password || Map.get(field, :secret, false)
      end)
      |> Enum.map(& &1.key)
      |> MapSet.new()

    # Build a map of field key (string) -> field type for coercion
    field_types =
      schema
      |> Enum.map(fn field -> {to_string(field.key), field.type} end)
      |> Map.new()

    # Convert atom keys to strings for consistent handling
    secret_field_strings = MapSet.new(secret_fields, &to_string/1)

    {secrets, config} =
      attrs
      |> Enum.split_with(fn {key, _value} ->
        MapSet.member?(secret_field_strings, to_string(key))
      end)

    # Coerce config values based on schema types
    coerced_config =
      config
      |> Enum.map(fn {key, value} ->
        field_type = Map.get(field_types, to_string(key))
        {key, coerce_value(value, field_type)}
      end)
      |> Map.new()

    {coerced_config, Map.new(secrets)}
  end

  # Coerce values based on schema field type
  defp coerce_value(value, :boolean), do: Backfill.Connectors.Utils.to_boolean(value)
  defp coerce_value(value, :number), do: to_number(value)
  defp coerce_value(value, :integer), do: to_integer(value)
  defp coerce_value(value, _type), do: value

  defp to_number(value) when is_number(value), do: value

  defp to_number(value) when is_binary(value) do
    case Float.parse(value) do
      {num, ""} -> num
      _ -> nil
    end
  end

  defp to_number(_), do: nil

  defp to_integer(value) when is_integer(value), do: value

  defp to_integer(value) when is_binary(value) do
    case Integer.parse(value) do
      {num, ""} -> num
      _ -> nil
    end
  end

  defp to_integer(_), do: nil

  @doc """
  Creates a TenantConnection with automatic secret separation and encryption.

  This function:
  1. Splits attrs into config and secrets based on schema
  2. Creates encrypted secret entries in tenant_secrets table
  3. Creates TenantConnection with config + secret_ref

  Required attrs:
  - `:connection_id` - Stable identifier for this connection
  - `:label` - Human-readable name

  Returns {:ok, tenant_connection} or {:error, ash_error}

  ## Examples

      schema = connector_module.connection_schema()

      {:ok, connection} = create_connection_with_secrets(
        tenant,
        :stripe,
        %{
          connection_id: "main",
          label: "Production Stripe",
          webhook_secret: "whsec_abc123"
        },
        schema
      )

      connection.config
      # => %{"connection_id" => "main"}

      connection.secret_ref
      # => "550e8400-e29b-41d4-a716-446655440000"
  """
  @spec create_connection_with_secrets(
          tenant :: struct(),
          connector_key :: atom(),
          attrs :: map(),
          schema :: list(),
          opts :: keyword()
        ) :: {:ok, TenantConnection.t()} | {:error, Ash.Error.t() | String.t()}
  def create_connection_with_secrets(tenant, connector_key, attrs, schema, opts \\ []) do
    {config, secrets} = split_config_and_secrets(attrs, schema)
    actor = Keyword.get(opts, :actor)

    # Generate secret reference UUID if there are secrets
    secret_ref = if map_size(secrets) > 0, do: Ecto.UUID.generate(), else: nil

    connection_id = get_field_value(attrs, :connection_id) || "main"
    label = get_field_value(attrs, :label) || default_label(connector_key)

    with {:ok, _} <-
           persist_new_secrets(tenant, connector_key, secrets, secret_ref) do
      account_id = get_field_value(attrs, :account_id)
      import_frequency = get_field_value(attrs, :import_frequency)
      enabled = get_field_value(attrs, :enabled, true)

      case Platform.create_connection(
             %{
               connector: to_string(connector_key),
               connection_id: connection_id,
               account_id: account_id,
               label: label,
               secret_ref: secret_ref,
               config: config,
               import_frequency: import_frequency,
               enabled: enabled
             },
             connection_opts(tenant, actor)
           ) do
        {:ok, connection} ->
          connector_module = Keyword.get(opts, :connector_module)

          run_on_connect(
            connection,
            tenant,
            connector_key,
            schema,
            secrets,
            connector_module,
            actor
          )

        error ->
          error
      end
    end
  end

  defp default_label(:stripe), do: "Stripe Account"

  defp default_label(key),
    do: key |> to_string() |> String.capitalize() |> Kernel.<>(" Connection")

  defp run_on_connect(connection, _tenant, _connector_key, _schema, _form_secrets, nil, _actor),
    do: {:ok, connection}

  defp run_on_connect(
         connection,
         tenant,
         connector_key,
         _schema,
         form_secrets,
         connector_module,
         actor
       ) do
    if function_exported?(connector_module, :on_connect, 3) do
      # Build full config including secrets from the form (not yet in DB for new connections)
      full_config =
        (connection.config || %{})
        |> atomize_map_keys()
        |> Map.merge(Map.new(form_secrets, fn {k, v} -> {to_atom(k), v} end))

      case connector_module.on_connect(connection, tenant, full_config) do
        {:ok, updates} ->
          apply_on_connect_updates(connection, tenant, connector_key, updates, actor)

        {:error, message} ->
          # Rollback: destroy the connection we just created
          Ash.destroy(connection, connection_opts(tenant, actor))
          {:error, message}
      end
    else
      {:ok, connection}
    end
  end

  defp apply_on_connect_updates(connection, _tenant, _connector_key, updates, _actor)
       when map_size(updates) == 0,
       do: {:ok, connection}

  defp apply_on_connect_updates(connection, tenant, connector_key, updates, actor) do
    new_secrets = Map.get(updates, :secrets, %{})
    new_config = Map.get(updates, :config, %{})
    new_attrs = Map.get(updates, :attrs, %{})

    # Persist any new secrets returned by on_connect
    secret_ref = connection.secret_ref || Ecto.UUID.generate()

    with {:ok, _} <- upsert_secrets(tenant, connector_key, new_secrets, secret_ref) do
      # Merge new config into existing config
      merged_config = Map.merge(connection.config || %{}, stringify_keys(new_config))

      update_attrs =
        Map.merge(
          %{config: merged_config, secret_ref: secret_ref},
          stringify_keys(new_attrs)
        )

      Platform.update_connection(connection, update_attrs, connection_opts(tenant, actor))
    end
  end

  @doc """
  Runs the on_disconnect callback for a connector before deletion.

  Loads full config with secrets, calls on_disconnect/3 if implemented.
  Errors are logged but return :ok regardless.
  """
  @spec run_on_disconnect(
          connection :: TenantConnection.t(),
          tenant :: struct(),
          connector_key :: atom(),
          connector_module :: module() | nil
        ) :: :ok
  def run_on_disconnect(_connection, _tenant, _connector_key, nil), do: :ok

  def run_on_disconnect(connection, tenant, connector_key, connector_module) do
    if function_exported?(connector_module, :on_disconnect, 3) do
      schema = connector_module.connection_schema()
      full_config = get_config_with_secrets(connection, tenant, connector_key, schema)

      case connector_module.on_disconnect(connection, tenant, full_config) do
        :ok ->
          :ok

        {:error, reason} ->
          require Logger
          Logger.warning("on_disconnect failed for #{connector_key}: #{reason}")
          :ok
      end
    else
      :ok
    end
  end

  @doc """
  Updates a TenantConnection with automatic secret handling.

  This function:
  1. Splits new attrs into config and secrets
  2. Updates or creates new secret entries if password fields changed
  3. Updates TenantConnection

  If a password field is provided in attrs, it replaces the old secret.
  If a password field is not provided, the old secret is preserved.

  Returns {:ok, tenant_connection} or {:error, ash_error}
  """
  @spec update_connection_with_secrets(
          connection :: TenantConnection.t(),
          tenant :: struct(),
          connector_key :: atom(),
          attrs :: map(),
          schema :: list(),
          opts :: keyword()
        ) :: {:ok, TenantConnection.t()} | {:error, Ash.Error.t()}
  def update_connection_with_secrets(connection, tenant, connector_key, attrs, schema, opts \\ []) do
    {config, secrets} = split_config_and_secrets(attrs, schema)
    actor = Keyword.get(opts, :actor)

    # Handle secret updates
    secret_ref = connection.secret_ref || Ecto.UUID.generate()

    with {:ok, _} <-
           upsert_secrets(tenant, connector_key, secrets, secret_ref) do
      # Merge new config with existing config
      merged_config = Map.merge(connection.config || %{}, config)

      update_attrs = %{
        label: get_field_value(attrs, :label) || connection.label,
        account_id: get_field_value(attrs, :account_id) || connection.account_id,
        config: merged_config,
        secret_ref: secret_ref,
        import_frequency:
          get_field_value(attrs, :import_frequency) || connection.import_frequency,
        enabled: get_field_value(attrs, :enabled, connection.enabled)
      }

      Platform.update_connection(connection, update_attrs, connection_opts(tenant, actor))
    end
  end

  @doc """
  Retrieves secrets for a connection and merges them with config.

  This is useful for test_connection/1 implementations that need access
  to both config and secrets.

  Returns a map with both config and decrypted secret values.

  ## Examples

      full_config = get_config_with_secrets(connection, tenant, :stripe, schema)
      # => %{
      #   "connection_id" => "main",
      #   "webhook_secret" => "whsec_abc123"  # decrypted
      # }
  """
  @spec get_config_with_secrets(
          connection :: TenantConnection.t(),
          tenant :: struct(),
          connector_key :: atom(),
          schema :: list()
        ) :: map()
  def get_config_with_secrets(connection, tenant, _connector_key, schema) do
    secret_fields =
      schema
      |> Enum.filter(fn field ->
        field.type == :password || Map.get(field, :secret, false)
      end)
      |> Enum.map(& &1.key)

    # Start with config and convert to atom keys
    full_config =
      (connection.config || %{})
      |> atomize_map_keys()

    # Add decrypted secrets if secret_ref exists
    if connection.secret_ref do
      secrets = load_secrets_for_fields(tenant, connection.secret_ref, secret_fields)
      Map.merge(full_config, secrets)
    else
      full_config
    end
  end

  defp load_secrets_for_fields(tenant, secret_ref, password_fields) do
    Enum.reduce(password_fields, %{}, fn field_key, acc ->
      case Secrets.get_by_ref(tenant, secret_ref, to_string(field_key)) do
        nil -> acc
        secret -> Map.put(acc, field_key, secret.encrypted_value)
      end
    end)
  end

  # Convert string keys to atom keys for connector compatibility
  defp atomize_map_keys(map) when is_map(map) do
    Map.new(map, fn
      {key, value} when is_binary(key) ->
        try do
          {String.to_existing_atom(key), value}
        rescue
          ArgumentError -> {key, value}
        end

      {key, value} ->
        {key, value}
    end)
  end

  # Private helper to safely get field values from attrs (handles both atom and string keys)
  defp get_field_value(attrs, key, default \\ nil) do
    Map.get(attrs, key) || Map.get(attrs, to_string(key)) || default
  end

  defp to_atom(key) when is_atom(key), do: key
  defp to_atom(key) when is_binary(key), do: String.to_atom(key)

  defp stringify_keys(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {to_string(k), v} end)
  end

  defp connection_opts(tenant, nil), do: [tenant: tenant.id, authorize?: false]
  defp connection_opts(tenant, actor), do: [tenant: tenant.id, actor: actor]

  defp persist_new_secrets(_tenant, _connector_key, secrets, _secret_ref)
       when map_size(secrets) == 0,
       do: {:ok, nil}

  defp persist_new_secrets(_tenant, _connector_key, _secrets, nil), do: {:ok, nil}

  defp persist_new_secrets(tenant, connector_key, secrets, secret_ref) do
    secrets
    |> Enum.reduce_while({:ok, secret_ref}, fn {field_key, value}, {:ok, ref} ->
      case Secrets.create_secret(%{
             tenant_id: tenant.id,
             connector: to_string(connector_key),
             name: to_string(field_key),
             ref: ref,
             encrypted_value: value
           }) do
        {:ok, _secret} -> {:cont, {:ok, ref}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp upsert_secrets(_tenant, _connector_key, secrets, _secret_ref) when map_size(secrets) == 0,
    do: {:ok, nil}

  defp upsert_secrets(tenant, connector_key, secrets, secret_ref) do
    Enum.reduce_while(secrets, {:ok, secret_ref}, fn {field_key, value}, {:ok, ref} ->
      upsert_single_secret(tenant, connector_key, field_key, value, ref)
    end)
  end

  defp upsert_single_secret(tenant, connector_key, field_key, value, ref) do
    case Secrets.get_by_ref(tenant, ref, to_string(field_key)) do
      nil ->
        case Secrets.create_secret(%{
               tenant_id: tenant.id,
               connector: to_string(connector_key),
               name: to_string(field_key),
               ref: ref,
               encrypted_value: value
             }) do
          {:ok, _secret} -> {:cont, {:ok, ref}}
          {:error, reason} -> {:halt, {:error, reason}}
        end

      existing_secret ->
        case Secrets.update_secret(existing_secret, %{encrypted_value: value}) do
          {:ok, _secret} -> {:cont, {:ok, ref}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
    end
  end
end
