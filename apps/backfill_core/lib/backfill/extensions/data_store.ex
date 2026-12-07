# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Extensions.DataStore do
  @moduledoc """
  Generic data store for extensions.

  Provides typed access to extension data stored in the `extension_data` table.
  Extensions define structs or embedded schemas for type safety; this module handles
  storage, retrieval, and casting.

  ## Example

      # Define a typed schema for your extension
      defmodule MyExtension.Schema do
        defstruct [:status, :url]
      end

      # Store data
      DataStore.put(:my_extension, :invoice, invoice_id, tenant_id, %{
        status: "active",
        url: "https://..."
      })

      # Retrieve with type casting
      {:ok, data} = DataStore.get(:my_extension, :invoice, invoice_id, tenant_id, MyExtension.Schema)
  """

  alias Backfill.Domains.Platform
  require Ash.Query

  @doc """
  Stores extension data for a resource.

  Uses upsert semantics - creates if not exists, updates if exists.
  """
  def put(extension_key, resource_type, resource_id, tenant_id, data, opts \\ [])
      when is_map(data) do
    attrs = %{
      tenant_id: tenant_id,
      extension_key: to_string(extension_key),
      resource_type: to_string(resource_type),
      resource_id: resource_id,
      data: stringify_keys(data)
    }

    Platform.create_extension_data(
      attrs,
      Keyword.put(Keyword.take(opts, [:actor, :authorize?]), :tenant, tenant_id)
    )
  end

  @doc """
  Retrieves extension data for a resource.

  If a schema module is provided, casts the data to that schema.

  ## Options
    - `:schema` - Module to cast data to (struct or Ash embedded resource)
  """
  def get(extension_key, resource_type, resource_id, tenant_id, opts \\ []) do
    schema_module = Keyword.get(opts, :schema)

    case Platform.get_extension_data_for_resource(
           to_string(extension_key),
           to_string(resource_type),
           resource_id,
           Keyword.put(Keyword.take(opts, [:actor, :authorize?]), :tenant, tenant_id)
         ) do
      {:ok, []} ->
        {:error, :not_found}

      {:ok, [record | _]} ->
        if schema_module do
          cast_to_schema(record.data, schema_module)
        else
          {:ok, record.data}
        end

      {:error, error} ->
        {:error, error}
    end
  end

  @doc """
  Updates extension data for a resource.

  Merges the new data with existing data.
  """
  def update(extension_key, resource_type, resource_id, tenant_id, updates, opts \\ [])
      when is_map(updates) do
    case get(extension_key, resource_type, resource_id, tenant_id, opts) do
      {:ok, existing} ->
        merged = Map.merge(existing, stringify_keys(updates))
        put(extension_key, resource_type, resource_id, tenant_id, merged, opts)

      {:error, :not_found} ->
        put(extension_key, resource_type, resource_id, tenant_id, updates, opts)

      error ->
        error
    end
  end

  @doc """
  Deletes extension data for a resource.
  """
  def delete(extension_key, resource_type, resource_id, tenant_id) do
    case Platform.get_extension_data_for_resource(
           to_string(extension_key),
           to_string(resource_type),
           resource_id,
           tenant: tenant_id
         ) do
      {:ok, []} ->
        {:ok, :not_found}

      {:ok, [record | _]} ->
        Platform.destroy_extension_data(record, tenant: tenant_id)

      {:error, error} ->
        {:error, error}
    end
  end

  @doc """
  Lists all extension data for a resource type.

  Useful for batch operations or reporting.

  ## Options
    - `:status` - Filter by status field in data
  """
  def list(extension_key, resource_type, tenant_id, opts \\ []) do
    status = Keyword.get(opts, :status)

    if status do
      Platform.list_extension_data_by_status(
        to_string(extension_key),
        to_string(resource_type),
        to_string(status),
        tenant: tenant_id
      )
    else
      Platform.list_extension_data_for_extension(
        to_string(extension_key),
        to_string(resource_type),
        tenant: tenant_id
      )
    end
  end

  @doc """
  Finds extension data by a field value in the data JSON.

  ## Parameters
    - extension_key: The extension identifier
    - resource_type: Type of resource (e.g., :invoice)
    - tenant_id: The tenant UUID
    - filters: Keyword list of field => value to match in data

  ## Returns
    - `{:ok, record}` if found
    - `{:error, :not_found}` if no match
  """
  def find_by(extension_key, resource_type, tenant_id, filters) when is_list(filters) do
    [{field, value} | _] = filters

    Platform.find_extension_data_by_field(
      to_string(extension_key),
      to_string(resource_type),
      to_string(field),
      value,
      tenant: tenant_id
    )
  end

  @doc """
  Checks if extension data exists for a resource.
  """
  def exists?(extension_key, resource_type, resource_id, tenant_id) do
    case get(extension_key, resource_type, resource_id, tenant_id) do
      {:ok, _} -> true
      {:error, :not_found} -> false
      {:error, _} -> false
    end
  end

  # Private helpers

  defp stringify_keys(map) when is_map(map) and not is_struct(map) do
    Map.new(map, fn
      {k, v} when is_atom(k) -> {Atom.to_string(k), stringify_keys(v)}
      {k, v} -> {k, stringify_keys(v)}
    end)
  end

  defp stringify_keys(list) when is_list(list) do
    Enum.map(list, &stringify_keys/1)
  end

  defp stringify_keys(value), do: value

  defp cast_to_schema(data, schema_module) do
    {:ok, struct(schema_module, atomize_keys(data))}
  rescue
    ArgumentError ->
      # Atom doesn't exist - return raw data
      {:ok, data}

    error ->
      {:error, {:cast_failed, error}}
  end

  defp atomize_keys(map) when is_map(map) and not is_struct(map) do
    Map.new(map, fn
      {k, v} when is_binary(k) ->
        key =
          try do
            String.to_existing_atom(k)
          rescue
            ArgumentError -> k
          end

        {key, atomize_keys(v)}

      {k, v} ->
        {k, atomize_keys(v)}
    end)
  end

  defp atomize_keys(list) when is_list(list) do
    Enum.map(list, &atomize_keys/1)
  end

  defp atomize_keys(value), do: value
end
