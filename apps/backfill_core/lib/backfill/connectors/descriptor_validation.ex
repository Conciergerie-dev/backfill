# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.DescriptorValidation do
  @moduledoc """
  Preflight checks for the supported native banking import contract.
  """

  alias Backfill.Connectors.{Descriptor, Stream}
  alias Backfill.Platform.ConnectorCurrencyCapabilities
  alias Crontab.CronExpression.Parser
  alias ExJsonSchema.Schema

  @supported_types ~w(bank_account bank_transaction)

  @spec validate(term(), String.t(), [String.t()]) :: :ok | {:error, String.t()}
  def validate(descriptor, host_version, supported_types \\ @supported_types)

  def validate(%Descriptor{} = descriptor, host_version, supported_types) do
    with :ok <- validate_identity(descriptor),
         :ok <- validate_versions(descriptor, host_version),
         :ok <- validate_capabilities(descriptor),
         :ok <- validate_types(descriptor.canonical_types, supported_types),
         :ok <- validate_streams(descriptor.streams),
         :ok <- validate_origins(descriptor.http_origins),
         :ok <- validate_settings_schema(descriptor.settings_schema, descriptor.secret_names) do
      ConnectorCurrencyCapabilities.validate_manifest(%{
        "currencyCapabilities" => descriptor.currency_capabilities
      })
    end
  end

  def validate(_descriptor, _host_version, _supported_types),
    do: {:error, "descriptor/0 must return a native Descriptor struct"}

  @doc """
  JSON schemas may use local references, but may not fetch remote schemas.
  """
  def local_schema?(%{} = value) do
    Enum.all?(value, fn
      {"$ref", "#" <> _rest} -> true
      {"$ref", _reference} -> false
      {key, nested} -> is_binary(key) and local_schema?(nested)
    end)
  end

  def local_schema?(value) when is_list(value), do: Enum.all?(value, &local_schema?/1)

  def local_schema?(value),
    do: is_binary(value) or is_number(value) or value in [nil, true, false]

  defp validate_identity(descriptor) do
    identifiers = [descriptor.key, descriptor.provider, descriptor.package]

    cond do
      not Enum.all?(identifiers, &(is_binary(&1) and Regex.match?(~r/^[a-z][a-z0-9_]*$/, &1))) ->
        {:error, "key, provider and package must be lowercase identifiers"}

      not is_binary(descriptor.name) or String.trim(descriptor.name) == "" ->
        {:error, "name must be a non-empty string"}

      true ->
        :ok
    end
  end

  defp validate_versions(%Descriptor{contract_version: version}, _host) when version != 1,
    do: {:error, "unsupported connector contract major; this host supports 1"}

  defp validate_versions(descriptor, host_version)
       when is_binary(descriptor.version) and is_binary(descriptor.host_requirement) and
              is_binary(host_version) do
    with {:ok, _package_version} <- Version.parse(descriptor.version),
         {:ok, host} <- Version.parse(host_version),
         {:ok, requirement} <- Version.parse_requirement(descriptor.host_requirement) do
      if Version.match?(host, requirement),
        do: :ok,
        else: {:error, "host #{host_version} does not match #{descriptor.host_requirement}"}
    else
      :error -> {:error, "package version and host requirement must use valid semantic versions"}
    end
  end

  defp validate_versions(_descriptor, _host_version),
    do: {:error, "package version and host requirement must be semantic version strings"}

  defp validate_capabilities(descriptor) do
    cond do
      descriptor.auth not in [:none, :api_token] ->
        {:error, "only :none and :api_token authentication are supported"}

      descriptor.auth_header not in [:bearer, :raw] ->
        {:error, "auth_header must be :bearer or :raw"}

      not valid_secrets?(descriptor.auth, descriptor.secret_names) ->
        {:error,
         "auth :api_token requires exactly secret_names: [\"api_token\"]; :none requires []"}

      not is_list(descriptor.capabilities) or :poll not in descriptor.capabilities ->
        {:error, "capabilities must declare :poll"}

      not Enum.all?(descriptor.capabilities, &(&1 in [:poll, :discover_options])) ->
        {:error, "unsupported capability; only :poll and :discover_options are supported"}

      true ->
        :ok
    end
  end

  defp valid_secrets?(:none, []), do: true
  defp valid_secrets?(:api_token, ["api_token"]), do: true
  defp valid_secrets?(_auth, _secrets), do: false

  defp validate_types(types, supported) when is_list(types) and types != [] do
    if length(Enum.uniq(types)) == length(types) and Enum.all?(types, &(&1 in supported)),
      do: :ok,
      else:
        {:error, "canonical_types must be unique and supported: #{Enum.join(supported, ", ")}"}
  end

  defp validate_types(_types, _supported),
    do: {:error, "canonical_types must contain at least one supported type"}

  defp validate_streams(streams) when is_list(streams) and streams != [] do
    Enum.reduce_while(streams, {:ok, MapSet.new()}, fn stream, {:ok, keys} ->
      case validate_stream(stream, keys) do
        :ok -> {:cont, {:ok, MapSet.put(keys, stream.key)}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, _keys} -> :ok
      error -> error
    end
  end

  defp validate_streams(_streams), do: {:error, "streams must contain at least one Stream"}

  defp validate_stream(%Stream{} = stream, keys) do
    cond do
      not is_binary(stream.key) or not Regex.match?(~r/^[a-z][a-z0-9_]*$/, stream.key) ->
        {:error, "stream keys must be lowercase identifiers"}

      MapSet.member?(keys, stream.key) ->
        {:error, "duplicate stream key #{stream.key}"}

      not is_binary(stream.label) or String.trim(stream.label) == "" ->
        {:error, "stream labels must be non-empty strings"}

      true ->
        validate_stream_options(stream)
    end
  end

  defp validate_stream(_stream, _keys), do: {:error, "streams must contain Stream structs"}

  defp validate_stream_options(stream) do
    cond do
      stream.mode not in [:poll, :backfill] or not is_boolean(stream.default_enabled?) ->
        {:error, "streams require :poll/:backfill mode and a boolean default_enabled?"}

      not is_integer(stream.cursor_version) or stream.cursor_version < 1 ->
        {:error, "stream cursor_version must be a positive integer"}

      true ->
        validate_schedule(stream.schedule)
    end
  end

  defp validate_schedule(nil), do: :ok

  defp validate_schedule(schedule) when is_binary(schedule) do
    case Parser.parse(schedule) do
      {:ok, _expression} -> :ok
      {:error, _reason} -> {:error, "stream schedule must be a valid cron expression"}
    end
  end

  defp validate_schedule(_schedule), do: {:error, "stream schedule must be a cron string or nil"}

  defp validate_origins(origins) when is_list(origins) do
    if Enum.all?(origins, &valid_origin?/1),
      do: :ok,
      else: {:error, "http_origins must contain exact HTTPS origins without paths or credentials"}
  end

  defp validate_origins(_origins), do: {:error, "http_origins must be a list"}

  defp valid_origin?(origin) when is_binary(origin) do
    case URI.new(origin) do
      {:ok,
       %URI{scheme: "https", host: host, path: path, query: nil, fragment: nil, userinfo: nil}} ->
        is_binary(host) and host != "" and not String.contains?(host, "*") and path in [nil, ""]

      _invalid ->
        false
    end
  end

  defp valid_origin?(_origin), do: false

  defp validate_settings_schema(%{"type" => "object"} = schema, secrets) do
    properties = Map.get(schema, "properties", %{})

    cond do
      not is_map(properties) ->
        {:error, "settings_schema.properties must be an object"}

      Enum.any?(secrets, &Map.has_key?(properties, &1)) ->
        {:error, "credentials must be declared as secrets, never settings"}

      not local_schema?(schema) ->
        {:error, "settings_schema must not contain remote references"}

      true ->
        resolve_settings_schema(schema)
    end
  end

  defp validate_settings_schema(_schema, _secrets),
    do: {:error, "settings_schema must be an object JSON Schema"}

  defp resolve_settings_schema(schema) do
    Schema.resolve(schema)
    :ok
  rescue
    _error in [
      Schema.InvalidSchemaError,
      Schema.InvalidReferenceError,
      Schema.UnsupportedSchemaVersionError,
      Schema.UndefinedRemoteSchemaResolverError
    ] ->
      {:error, "settings_schema is invalid"}
  end
end
