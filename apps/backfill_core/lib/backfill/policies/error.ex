# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.Error do
  @moduledoc """
  Error taxonomy for policy execution errors.

  Provides structured error types with consistent shape for storage in policy_runs.error.
  """

  defmodule ValidationError do
    @moduledoc "Invalid canonical data - missing required fields or invalid format"
    defexception [:message, :context]

    def exception(opts) do
      message = Keyword.fetch!(opts, :message)
      context = Keyword.get(opts, :context, %{})
      %__MODULE__{message: message, context: context}
    end
  end

  defmodule BalanceError do
    @moduledoc "Debits ≠ Credits"
    defexception [:message, :context]

    def exception(opts) do
      message = Keyword.fetch!(opts, :message)
      context = Keyword.get(opts, :context, %{})
      %__MODULE__{message: message, context: context}
    end
  end

  defmodule ConfigError do
    @moduledoc "Missing required configuration"
    defexception [:message, :context]

    def exception(opts) do
      message = Keyword.fetch!(opts, :message)
      context = Keyword.get(opts, :context, %{})
      %__MODULE__{message: message, context: context}
    end
  end

  defmodule TransformationError do
    @moduledoc "Uncaught exception during rule execution"
    defexception [:message, :context]

    def exception(opts) do
      message = Keyword.fetch!(opts, :message)
      context = Keyword.get(opts, :context, %{})
      %__MODULE__{message: message, context: context}
    end
  end

  @doc """
  Converts an exception to a structured error map for storage.
  All returned maps are guaranteed to be JSON-serializable.
  """
  def to_error_map(%{__struct__: module, errors: errors})
      when is_atom(module) and is_list(errors) do
    error_messages = Enum.map_join(errors, "; ", &extract_error_message/1)

    %{
      category: "ash_error",
      message: error_messages,
      context: %{
        "error_type" => inspect(module),
        "error_count" => length(errors)
      },
      stacktrace: []
    }
  end

  def to_error_map(%ValidationError{} = error) do
    %{
      category: "validation_failed",
      message: error.message,
      context: sanitize_context(error.context),
      stacktrace: []
    }
  end

  def to_error_map(%BalanceError{} = error) do
    %{
      category: "balance_mismatch",
      message: error.message,
      context: sanitize_context(error.context),
      stacktrace: []
    }
  end

  def to_error_map(%ConfigError{} = error) do
    %{
      category: "config_missing",
      message: error.message,
      context: sanitize_context(error.context),
      stacktrace: []
    }
  end

  def to_error_map(%TransformationError{} = error) do
    %{
      category: "transformation_error",
      message: error.message,
      context: sanitize_context(error.context),
      stacktrace: []
    }
  end

  def to_error_map(error) when is_exception(error) do
    %{
      category: "exception",
      message: Exception.message(error),
      context: %{"exception_type" => inspect(error.__struct__)},
      stacktrace: []
    }
  end

  # Catch-all for any other value
  def to_error_map(error) do
    %{
      category: "unknown_error",
      message: inspect(error, limit: 500, printable_limit: 500),
      context: %{},
      stacktrace: []
    }
  end

  # Ensure context map only contains JSON-serializable values
  defp sanitize_context(context) when is_map(context) do
    context
    |> Enum.map(fn {k, v} -> {to_string(k), sanitize_value(v)} end)
    |> Map.new()
  end

  defp sanitize_context(_), do: %{}

  defp sanitize_value(v) when is_binary(v), do: v
  defp sanitize_value(v) when is_number(v), do: v
  defp sanitize_value(v) when is_boolean(v), do: v
  defp sanitize_value(v) when is_atom(v), do: to_string(v)
  defp sanitize_value(v) when is_list(v), do: Enum.map(v, &sanitize_value/1)
  defp sanitize_value(v) when is_map(v), do: sanitize_context(v)
  defp sanitize_value(v), do: inspect(v, limit: 200)

  defp extract_error_message(%{message: message}) when is_binary(message), do: message

  defp extract_error_message(%{__struct__: module} = error) do
    if Code.ensure_loaded?(module) and function_exported?(module, :message, 1) do
      try do
        module.message(error)
      rescue
        _ -> inspect(error, limit: 200)
      end
    else
      inspect(error, limit: 200)
    end
  end

  defp extract_error_message(error), do: inspect(error, limit: 200)
end
