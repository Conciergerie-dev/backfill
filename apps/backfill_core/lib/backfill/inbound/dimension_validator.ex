# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.DimensionValidator do
  @moduledoc """
  Validates dimensions in API payloads before document processing.

  Provides validation against tenant's DimensionDefinition records with
  configurable validation modes (strict, warn, permissive).

  ## Usage

      case DimensionValidator.validate_payload(tenant_id, params, scope: "invoice", mode: :strict) do
        :ok -> proceed_with_dispatch()
        {:error, errors} -> return_422_with_errors(errors)
      end

  ## Validation Modes

  - `:strict` - Return errors for unknown/invalid dimensions (blocks processing)
  - `:warn` - Log warnings but allow processing to continue
  - `:permissive` - Skip all dimension validation
  """

  alias Backfill.Ledger.Reports.DimensionValidator, as: LedgerValidator

  require Logger

  @doc """
  Validates dimensions in an API payload.

  Extracts dimensions from the payload and validates them against
  the tenant's DimensionDefinition records.

  ## Parameters
  - `tenant_id` - The tenant UUID
  - `payload` - The API payload map
  - `opts` - Options:
    - `:scope` - Document scope (e.g., "invoice", "payment")
    - `:mode` - Validation mode: `:strict`, `:warn`, or `:permissive` (default: `:warn`)

  ## Returns
  - `:ok` - Validation passed or mode is permissive
  - `{:error, errors}` - Validation failed in strict mode
  """
  @spec validate_payload(Ecto.UUID.t(), map(), keyword()) :: :ok | {:error, map()}
  def validate_payload(tenant_id, payload, opts \\ []) when is_map(payload) do
    mode = Keyword.get(opts, :mode, :warn)

    if mode == :permissive do
      :ok
    else
      dimensions = extract_dimensions(payload)
      scope = Keyword.get(opts, :scope, infer_scope(payload))

      validate_dimensions(tenant_id, dimensions, scope, mode)
    end
  end

  @doc """
  Parses the X-Dimension-Mode header value into an atom.

  ## Examples

      iex> parse_mode_header("strict")
      :strict

      iex> parse_mode_header(nil)
      :warn
  """
  @spec parse_mode_header(String.t() | nil) :: :strict | :warn | :permissive
  def parse_mode_header(nil), do: :warn
  def parse_mode_header("strict"), do: :strict
  def parse_mode_header("permissive"), do: :permissive
  def parse_mode_header(_), do: :warn

  @doc """
  Formats dimension validation errors for API response.

  Returns a map suitable for JSON encoding in a 422 response.
  """
  @spec format_api_errors(list()) :: map()
  def format_api_errors(errors) when is_list(errors) do
    %{
      error: "dimension_validation_failed",
      message: "One or more dimension values are invalid",
      details: Enum.map(errors, &format_single_error/1)
    }
  end

  # Private functions

  defp extract_dimensions(payload) do
    # Check both string and atom keys for dimensions
    dimensions =
      Map.get(payload, "dimensions") ||
        Map.get(payload, :dimensions) ||
        %{}

    if is_map(dimensions), do: dimensions, else: %{}
  end

  defp infer_scope(payload) do
    # Try to infer scope from payload keys
    cond do
      Map.has_key?(payload, "invoice_id") or Map.has_key?(payload, :invoice_id) -> "invoice"
      Map.has_key?(payload, "payment_id") or Map.has_key?(payload, :payment_id) -> "payment"
      Map.has_key?(payload, "memo_id") or Map.has_key?(payload, :memo_id) -> "credit_memo"
      Map.has_key?(payload, "bill_id") or Map.has_key?(payload, :bill_id) -> "vendor_bill"
      true -> "document"
    end
  end

  defp validate_dimensions(_tenant_id, dimensions, _scope, _mode) when dimensions == %{} do
    :ok
  end

  defp validate_dimensions(tenant_id, dimensions, scope, mode) do
    case LedgerValidator.validate_for_posting(tenant_id, scope, dimensions, mode: mode) do
      :ok ->
        :ok

      {:warn, warnings} ->
        log_warnings(warnings, tenant_id, scope)
        :ok

      {:error, errors} ->
        {:error, format_api_errors(errors)}
    end
  end

  defp log_warnings(warnings, tenant_id, scope) do
    Enum.each(warnings, fn warning ->
      Logger.warning("API dimension validation warning",
        tenant_id: tenant_id,
        scope: scope,
        warning: inspect(warning)
      )
    end)
  end

  defp format_single_error({:unknown_key, key}) do
    %{
      type: "unknown_key",
      key: key,
      message: "Dimension key '#{key}' is not defined for this tenant"
    }
  end

  defp format_single_error({:invalid_value, key, message}) do
    %{
      type: "invalid_value",
      key: key,
      message: message
    }
  end

  defp format_single_error({:missing_required, key}) do
    %{
      type: "missing_required",
      key: key,
      message: "Required dimension '#{key}' is missing"
    }
  end

  defp format_single_error({:type_mismatch, key, expected, value}) do
    %{
      type: "type_mismatch",
      key: key,
      message: "Expected #{expected} but got #{inspect(value)}"
    }
  end

  defp format_single_error(other) do
    %{
      type: "unknown",
      message: inspect(other)
    }
  end
end
