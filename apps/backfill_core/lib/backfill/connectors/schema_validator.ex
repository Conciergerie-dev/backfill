# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.SchemaValidator do
  @moduledoc """
  Validates canonical documents against JSON schemas.

  Provides runtime validation of canonical documents before storage,
  ensuring data quality and consistency across the pipeline.

  ## Usage

      case SchemaValidator.validate(:invoice, canonical) do
        :ok -> proceed_with_storage(canonical)
        {:error, errors} -> handle_validation_errors(errors)
      end

  ## Validation Modes

  - `:strict` - Fail on any validation error (default)
  - `:warn` - Log warnings but don't fail
  - `:skip` - Skip validation entirely (for performance-critical paths)

  ## Schema Resolution

  Schemas are loaded from `priv/schemas/finance/{type}/v1.json`
  and cached in memory for performance.
  """

  require Logger

  alias Backfill.Contracts.SchemaArtifacts

  @extra_schemas [
    :adjustment,
    :contribution,
    :payout_reversal,
    :reserve_transaction,
    :stripe_fee,
    :topup
  ]

  @known_schemas Map.new(
                   SchemaArtifacts.artifact_names() ++ @extra_schemas,
                   &{Atom.to_string(&1), &1}
                 )

  # Cache resolved schemas in an ETS table for performance
  @schema_cache :schema_validator_cache

  defp schemas_base_path do
    Application.app_dir(:backfill_core, "priv/schemas/finance")
  end

  @doc """
  Validates a canonical document against its schema.

  Returns `:ok` if valid, `{:error, errors}` otherwise.

  ## Parameters

    - `schema_type` - Atom identifying the schema (e.g., `:invoice`, `:payment`)
    - `canonical` - The canonical document map to validate
    - `opts` - Optional validation options:
      - `:mode` - `:strict` (default), `:warn`, or `:skip`

  ## Examples

      iex> validate(:invoice, %{"invoice_id" => "inv_123", ...})
      :ok

      iex> validate(:invoice, %{"invoice_id" => nil})
      {:error, [%{path: "/invoice_id", message: "Expected string, got null"}]}
  """
  def validate(schema_type, canonical, opts \\ []) do
    mode = Keyword.get(opts, :mode, :strict)

    case mode do
      :skip ->
        :ok

      _ ->
        do_validate(schema_type, canonical, mode)
    end
  end

  @doc """
  Validates a canonical document, raising on errors.

  Useful for pipelines where validation failure should halt processing.
  """
  def validate!(schema_type, canonical, opts \\ []) do
    case validate(schema_type, canonical, opts) do
      :ok -> :ok
      {:error, errors} -> raise "Schema validation failed: #{inspect(errors)}"
    end
  end

  @doc """
  Returns whether a schema exists for the given type.
  """
  def schema_exists?(schema_type) do
    schema_path(schema_type) |> File.exists?()
  end

  @doc """
  Returns a list of all available schema types.
  """
  def available_schemas do
    Path.wildcard(Path.join(schemas_base_path(), "*/v1.json"))
    |> Enum.flat_map(fn path ->
      name = path |> Path.dirname() |> Path.basename()

      case Map.fetch(@known_schemas, name) do
        {:ok, schema} -> [schema]
        :error -> []
      end
    end)
  end

  # Private implementation

  defp do_validate(schema_type, canonical, mode) do
    with {:ok, resolved_schema} <- get_resolved_schema(schema_type),
         validation_result <- ExJsonSchema.Validator.validate(resolved_schema, canonical) do
      case validation_result do
        :ok ->
          :ok

        {:error, errors} ->
          formatted_errors = Enum.map(errors, &format_error/1)

          case mode do
            :warn ->
              Logger.warning(
                "[SchemaValidator] #{schema_type} validation warnings: #{inspect(formatted_errors)}"
              )

              :ok

            :strict ->
              {:error, formatted_errors}
          end
      end
    end
  end

  defp get_resolved_schema(schema_type) do
    # Try to get from cache first
    case get_cached_schema(schema_type) do
      {:ok, schema} ->
        {:ok, schema}

      :not_cached ->
        # Load and resolve the schema
        case load_and_resolve_schema(schema_type) do
          {:ok, resolved} ->
            cache_schema(schema_type, resolved)
            {:ok, resolved}

          error ->
            error
        end
    end
  end

  defp get_cached_schema(schema_type) do
    if :ets.whereis(@schema_cache) != :undefined do
      case :ets.lookup(@schema_cache, schema_type) do
        [{^schema_type, schema}] -> {:ok, schema}
        [] -> :not_cached
      end
    else
      :not_cached
    end
  end

  defp cache_schema(schema_type, resolved_schema) do
    ensure_cache_exists()
    :ets.insert(@schema_cache, {schema_type, resolved_schema})
  end

  defp ensure_cache_exists do
    if :ets.whereis(@schema_cache) == :undefined do
      :ets.new(@schema_cache, [:named_table, :public, :set, read_concurrency: true])
    end
  end

  defp load_and_resolve_schema(schema_type) do
    path = schema_path(schema_type)

    with {:ok, content} <- File.read(path),
         {:ok, schema} <- Jason.decode(content),
         {:ok, resolved} <- resolve_schema(schema) do
      {:ok, resolved}
    else
      {:error, :enoent} ->
        {:error, {:schema_not_found, schema_type}}

      {:error, %Jason.DecodeError{} = reason} ->
        {:error, {:invalid_json, reason}}

      {:error, reason} ->
        {:error, {:schema_error, reason}}
    end
  end

  defp resolve_schema(schema) do
    case ExJsonSchema.Schema.resolve(schema) do
      {:ok, resolved} -> {:ok, resolved}
      # Handle different versions of ex_json_schema
      resolved when is_map(resolved) -> {:ok, resolved}
      {:error, reason} -> {:error, {:resolution_failed, reason}}
    end
  rescue
    e -> {:error, {:resolution_failed, e}}
  end

  defp schema_path(schema_type) do
    type_string = Atom.to_string(schema_type)
    Path.join([schemas_base_path(), type_string, "v1.json"])
  end

  defp format_error({message, path}) do
    %{
      path: path,
      message: message
    }
  end

  defp format_error(error) do
    %{
      path: "#",
      message: inspect(error)
    }
  end
end
