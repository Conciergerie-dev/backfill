# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Validator do
  @moduledoc """
  Runtime validation for contract-derived JSON Schemas.

  Contracts remain the schema authority; this module resolves the contract's
  generated JSON Schema and validates serialized payload maps against it.
  """

  @doc """
  Validates a serialized payload map against a contract module's JSON Schema.

  Returns `:ok` when the payload conforms, otherwise
  `{:error, %{field_path => [message, ...]}}`.
  """
  def validate(contract_module, params)
      when is_atom(contract_module) and is_map(params) do
    with {:ok, resolved} <- get_resolved_schema(contract_module) do
      case ExJsonSchema.Validator.validate(resolved, params) do
        :ok ->
          :ok

        {:error, errors} ->
          {:error, Enum.reduce(errors, %{}, &accumulate_error/2)}
      end
    end
  end

  def validate(_contract_module, _params), do: {:error, %{"payload" => ["must be a map"]}}

  defp get_resolved_schema(contract_module) do
    case :persistent_term.get(cache_key(contract_module), :missing) do
      :missing ->
        with {:ok, resolved} <- resolve_schema(contract_module) do
          :persistent_term.put(cache_key(contract_module), resolved)
          {:ok, resolved}
        end

      resolved ->
        {:ok, resolved}
    end
  end

  defp resolve_schema(contract_module) do
    schema = contract_module.json_schema()

    case ExJsonSchema.Schema.resolve(schema) do
      {:ok, resolved} ->
        {:ok, resolved}

      resolved when is_map(resolved) ->
        {:ok, resolved}

      {:error, reason} ->
        {:error, %{"payload" => ["schema resolution failed: #{inspect(reason)}"]}}
    end
  rescue
    exception ->
      {:error, %{"payload" => ["schema resolution failed: #{Exception.message(exception)}"]}}
  end

  defp cache_key(contract_module), do: {__MODULE__, contract_module}

  defp accumulate_error({message, path}, acc) do
    Map.update(acc, normalize_path(path), [message], &[message | &1])
  end

  defp accumulate_error(other, acc) do
    Map.update(acc, "payload", [inspect(other)], &[inspect(other) | &1])
  end

  defp normalize_path(path) when is_binary(path) do
    case String.split(String.trim_leading(path, "#/"), "/", trim: true) do
      [] -> "payload"
      segments -> build_path(segments)
    end
  end

  defp normalize_path(_path), do: "payload"

  defp build_path([segment | rest]) do
    Enum.reduce(rest, segment, fn segment, acc ->
      if integer_segment?(segment) do
        acc <> "[#{segment}]"
      else
        acc <> "." <> segment
      end
    end)
  end

  defp integer_segment?(segment) do
    case Integer.parse(segment) do
      {_int, ""} -> true
      _ -> false
    end
  end
end
