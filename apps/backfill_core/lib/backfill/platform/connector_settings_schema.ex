# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorSettingsSchema do
  @moduledoc """
  Validates connector connection settings against a connector settings JSON Schema.

  Secret fields are excluded by default because host-owned secrets are stored
  outside `connector_connections.settings`. Callers that validate a submitted
  settings form can opt into secret sentinel validation with `:include_secrets?`.
  """

  @type errors :: %{String.t() => [String.t()]}

  @spec validate(map(), map(), keyword()) :: :ok | {:error, errors()}
  def validate(schema, settings, opts \\ [])

  def validate(%{"properties" => properties} = schema, settings, opts)
      when is_map(properties) and is_map(settings) do
    schema = validation_schema(schema, opts)
    validation_settings = settings_for_validation(schema, settings, opts)

    with {:ok, resolved_schema} <- resolve_json_schema(schema) do
      case ExJsonSchema.Validator.validate(resolved_schema, validation_settings) do
        :ok -> :ok
        {:error, errors} -> {:error, Enum.reduce(errors, %{}, &accumulate_error/2)}
      end
    end
  rescue
    error ->
      {:error, %{"settings" => ["schema validation failed: #{Exception.message(error)}"]}}
  end

  def validate(_schema, _settings, _opts), do: :ok

  defp validation_schema(schema, opts) do
    if Keyword.get(opts, :include_secrets?, false) do
      schema
    else
      settings_only_schema(schema)
    end
  end

  defp settings_only_schema(%{"properties" => properties} = schema) do
    secret_keys =
      properties
      |> Enum.filter(fn {_key, property} -> is_map(property) and property["x-secret"] == true end)
      |> Enum.map(fn {key, _property} -> key end)
      |> MapSet.new()

    properties =
      properties
      |> Enum.reject(fn {key, _property} -> MapSet.member?(secret_keys, key) end)
      |> Map.new()

    required =
      schema
      |> Map.get("required", [])
      |> Enum.reject(&MapSet.member?(secret_keys, &1))

    schema
    |> Map.put("properties", properties)
    |> Map.put("required", required)
  end

  defp settings_for_validation(%{"properties" => properties} = schema, settings, opts) do
    required = schema |> Map.get("required", []) |> MapSet.new()

    settings
    |> Map.new(fn {key, value} ->
      {key, schema_validation_value(Map.get(properties, key, %{}), value)}
    end)
    |> Map.merge(secret_settings_for_validation(properties, opts))
    |> Enum.reject(fn {key, value} -> optional_empty_schema_value?(required, key, value) end)
    |> Map.new()
  end

  defp secret_settings_for_validation(properties, opts) do
    if Keyword.get(opts, :include_secrets?, false) do
      secret_values = Keyword.get(opts, :secret_values, %{}) || %{}
      configured_secret_keys = configured_secret_keys(opts)

      build_secret_settings(properties, secret_values, configured_secret_keys)
    else
      %{}
    end
  end

  defp build_secret_settings(properties, secret_values, configured_secret_keys) do
    properties
    |> Enum.filter(fn {_key, property} ->
      is_map(property) and property["x-secret"] == true
    end)
    |> Enum.reduce(%{}, fn {key, _property}, acc ->
      secret_setting_for_validation(acc, key, secret_values, configured_secret_keys)
    end)
  end

  defp secret_setting_for_validation(acc, key, secret_values, configured_secret_keys) do
    cond do
      present?(Map.get(secret_values, key)) ->
        Map.put(acc, key, Map.fetch!(secret_values, key))

      MapSet.member?(configured_secret_keys, key) ->
        Map.put(acc, key, "__configured_secret__")

      true ->
        acc
    end
  end

  defp configured_secret_keys(opts) do
    case Keyword.get(opts, :configured_secret_keys, MapSet.new()) do
      %MapSet{} = keys -> keys
      keys when is_list(keys) -> MapSet.new(keys)
      _keys -> MapSet.new()
    end
  end

  defp present?(value), do: value not in [nil, ""]

  defp schema_validation_value(%{"x-multi" => true, "type" => "string"}, value)
       when is_list(value),
       do: Enum.join(value, ",")

  defp schema_validation_value(_property, value), do: value

  defp optional_empty_schema_value?(required, key, value) when value in [nil, "", []],
    do: not MapSet.member?(required, key)

  defp optional_empty_schema_value?(_required, _key, _value), do: false

  defp resolve_json_schema(schema) do
    case ExJsonSchema.Schema.resolve(schema) do
      {:ok, resolved} ->
        {:ok, resolved}

      {:error, reason} ->
        {:error, %{"settings" => ["schema resolution failed: #{inspect(reason)}"]}}

      resolved ->
        {:ok, resolved}
    end
  end

  defp accumulate_error({message, path}, acc) do
    Map.update(acc, normalize_path(path), [message], fn messages ->
      messages ++ [message]
    end)
  end

  defp accumulate_error(%{message: message, path: path}, acc) do
    Map.update(acc, normalize_path(path), [to_string(message)], fn messages ->
      messages ++ [to_string(message)]
    end)
  end

  defp accumulate_error(error, acc) do
    Map.update(acc, "settings", [inspect(error)], fn messages ->
      messages ++ [inspect(error)]
    end)
  end

  defp normalize_path("#"), do: "settings"
  defp normalize_path(""), do: "settings"

  defp normalize_path(path) when is_binary(path) do
    case path |> String.trim_leading("#/") |> String.split("/", trim: true) do
      [] -> "settings"
      [field | _rest] -> field
    end
  end

  defp normalize_path(path) when is_list(path) do
    case Enum.map(path, &to_string/1) do
      [] -> "settings"
      [field | _rest] -> field
    end
  end

  defp normalize_path(_path), do: "settings"
end
