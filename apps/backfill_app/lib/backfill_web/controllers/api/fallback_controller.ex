# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Api.FallbackController do
  @moduledoc """
  Fallback controller for API error handling.

  Converts error tuples into standardized JSON responses following
  the CLI-friendly response format defined in ResponseHelpers.
  """
  use BackfillWeb, :controller

  require Logger

  alias Backfill.Ledger.PeriodLock
  alias BackfillWeb.Api.ResponseHelpers

  # Dimension validation errors (quarantine-related)
  def call(conn, {:error, {:dimension_validation_failed, errors}}) do
    json_error(conn, :unprocessable_entity, %{
      status: "error",
      code: "dimension_validation_failed",
      message: "Dimension validation failed",
      errors: format_dimension_errors(errors)
    })
  end

  # Invalid payload with metadata (quarantine support)
  def call(conn, {:error, {:invalid_payload, errors, meta}}) do
    json_error(conn, :unprocessable_entity, %{
      status: "error",
      code: "validation_error",
      message: "Invalid payload",
      errors: ResponseHelpers.format_field_errors(errors),
      details: errors,
      quarantine_id: Map.get(meta || %{}, :quarantine_id)
    })
  end

  # Invalid payload without metadata
  def call(conn, {:error, {:invalid_payload, errors}}) do
    json_error(conn, :unprocessable_entity, %{
      status: "error",
      code: "validation_error",
      message: "Invalid payload",
      errors: ResponseHelpers.format_field_errors(errors),
      details: errors,
      quarantine_id: nil
    })
  end

  # Canonical contract validation errors
  def call(conn, {:error, {:invalid_contract, errors}}) do
    json_error(conn, :unprocessable_entity, %{
      status: "error",
      code: "validation_error",
      message: "Invalid contract",
      errors: ResponseHelpers.format_field_errors(errors),
      details: errors,
      quarantine_id: nil
    })
  end

  # Not found errors
  def call(conn, {:error, {:not_found, message}}) do
    ResponseHelpers.not_found(conn, message)
  end

  # State conflicts
  def call(conn, {:error, {:conflict, message}}) do
    json_error(conn, :conflict, %{
      status: "error",
      code: "conflict",
      message: message
    })
  end

  # Malformed client requests
  def call(conn, {:error, {:bad_request, message}}) do
    json_error(conn, :bad_request, %{
      status: "error",
      code: "bad_request",
      message: message
    })
  end

  def call(conn, {:error, {:invalid_idempotency_key, message}}) do
    json_error(conn, :bad_request, %{
      status: "error",
      code: "invalid_idempotency_key",
      message: message
    })
  end

  # Server errors with message
  def call(conn, {:error, {:server_error, message}}) do
    ResponseHelpers.server_error(conn, message)
  end

  # Unsupported document type
  def call(conn, {:error, :unsupported_document}) do
    ResponseHelpers.validation_error(conn, "Unsupported document type",
      code: "unsupported_document"
    )
  end

  # Unsupported workflow
  def call(conn, {:error, :unsupported_workflow}) do
    ResponseHelpers.validation_error(conn, "Unsupported document type or provider",
      code: "unsupported_workflow"
    )
  end

  # Processing failed (quarantine-related)
  def call(conn, {:error, {:processing_failed, meta}}) do
    json_error(conn, :unprocessable_entity, %{
      status: "error",
      code: "processing_failed",
      message: "Unable to persist document",
      reason: Map.get(meta || %{}, :reason, "unknown"),
      quarantine_id: Map.get(meta || %{}, :quarantine_id)
    })
  end

  # Workflow logging failed
  def call(conn, {:error, {:workflow_logging_failed, _reason}}) do
    ResponseHelpers.server_error(conn, "Unable to record workflow execution")
  end

  # KeyError exception (workflow crash)
  def call(conn, {:error, %KeyError{} = exception}) do
    call(conn, {:error, {:exception, exception}})
  end

  # Period close validation errors
  def call(conn, {:error, %PeriodLock.PeriodClosedError{} = error}) do
    period_closed_response(conn, error)
  end

  # Generic exception
  def call(conn, {:error, {:exception, exception}}) do
    Logger.error(fn -> "Workflow crashed: #{Exception.message(exception)}" end)

    json_error(conn, :internal_server_error, %{
      status: "error",
      code: "workflow_crashed",
      message: "Workflow crashed"
    })
  end

  # Ash validation errors
  def call(conn, {:error, %Ash.Error.Invalid{} = error}) do
    if PeriodLock.period_closed?(error) do
      period_closed_response(conn, error)
    else
      json_error(conn, :unprocessable_entity, %{
        status: "error",
        code: "validation_error",
        message: "Validation failed",
        errors: ResponseHelpers.format_ash_errors(error)
      })
    end
  end

  # Catch-all for unhandled errors
  def call(conn, {:error, reason}) do
    Logger.error("Unhandled error in FallbackController: #{inspect(reason)}")

    ResponseHelpers.server_error(conn, "Internal server error")
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  defp format_dimension_errors(errors) when is_map(errors) do
    Enum.flat_map(errors, fn {field, messages} ->
      messages
      |> List.wrap()
      |> Enum.map(fn msg ->
        %{field: to_string(field), code: "dimension_invalid", message: msg}
      end)
    end)
  end

  defp format_dimension_errors(errors), do: errors

  defp json_error(conn, status, response) do
    conn
    |> put_status(status)
    |> json(ResponseHelpers.with_request_id(conn, response))
  end

  defp period_closed_response(conn, error) do
    reason = PeriodLock.period_closed_reason(error) || "The accounting period is closed."

    json_error(conn, :unprocessable_entity, %{
      status: "error",
      code: "period_closed",
      message: reason,
      errors: [
        %{
          field: "entry_date",
          code: "period_closed",
          message: reason
        }
      ],
      details: %{
        type: "period_closed",
        reason: reason
      },
      quarantine_id: nil
    })
  end
end
