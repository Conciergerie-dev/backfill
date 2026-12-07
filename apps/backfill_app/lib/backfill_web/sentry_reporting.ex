# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SentryReporting do
  @moduledoc """
  Bridges acute operational telemetry into Sentry.
  """

  require Logger

  @handler_id {__MODULE__, :acute_ops}
  @reason_category_pattern ~r/^[a-z_.]+$/

  @doc "Whether this instance has explicitly enabled Sentry."
  def enabled? do
    dsn = Application.get_env(:sentry, :dsn) || System.get_env("SENTRY_DSN")

    not Application.get_env(:sentry, :test_mode, false) and is_binary(dsn) and
      String.trim(dsn) != ""
  end

  @doc "Attaches Sentry reporting handlers for acute operational telemetry."
  def attach do
    :telemetry.detach(@handler_id)

    :telemetry.attach_many(
      @handler_id,
      [
        [:backfill, :quarantine, :created],
        [:backfill, :connection_health, :transition]
      ],
      &__MODULE__.handle_event/4,
      nil
    )
  end

  @doc "Reports Oban errors only on the final attempt."
  def report_oban_error?(_worker, %{attempt: attempt, max_attempts: max_attempts})
      when is_integer(attempt) and is_integer(max_attempts) do
    attempt >= max_attempts
  end

  def report_oban_error?(_worker, _job), do: true

  @doc false
  def handle_event(event, measurements, metadata, config) do
    report_event(event, measurements, metadata, config)
  rescue
    error ->
      Logger.error("""
      Failed to report acute operational telemetry to Sentry:

      #{Exception.format(:error, error, __STACKTRACE__)}\
      """)

      :ok
  catch
    kind, reason ->
      Logger.error(
        "Failed to report acute operational telemetry to Sentry: #{kind}: #{inspect(reason)}"
      )

      :ok
  end

  defp report_event([:backfill, :quarantine, :created], _measurements, metadata, _config) do
    workflow = metadata_text(metadata, :workflow, "unknown")
    reason = metadata_text(metadata, :reason, "unknown")

    Sentry.capture_message("Quarantine record created",
      level: :warning,
      fingerprint: ["quarantine", workflow, quarantine_reason_fingerprint(reason)],
      tags: %{
        "signal" => "quarantine",
        "workflow" => workflow,
        "reason" => reason
      },
      extra: %{
        quarantine_record_id: Map.get(metadata, :record_id),
        tenant_id: Map.get(metadata, :tenant_id),
        status: Map.get(metadata, :status),
        reason: reason
      }
    )

    :ok
  end

  defp report_event(
         [:backfill, :connection_health, :transition],
         _measurements,
         metadata,
         _config
       ) do
    status = metadata_text(metadata, :status, "unknown")
    connector = metadata_text(metadata, :connector, "unknown")

    Sentry.capture_message("Connection health transition: #{status}",
      level: :error,
      fingerprint: ["connection-health", status, connector],
      tags: %{
        "signal" => "connection_health",
        "connector" => connector,
        "status" => status
      },
      extra: %{
        tenant_id: Map.get(metadata, :tenant_id),
        connection_id: Map.get(metadata, :connection_id),
        connection_name: Map.get(metadata, :connection_name),
        consecutive_failures: Map.get(metadata, :consecutive_failures),
        last_error_class: Map.get(metadata, :last_error_class)
      }
    )

    :ok
  end

  defp quarantine_reason_fingerprint(reason) do
    if Regex.match?(@reason_category_pattern, reason), do: reason, else: "other"
  end

  defp metadata_text(metadata, key, fallback) do
    case Map.get(metadata, key) do
      nil -> fallback
      value when is_binary(value) -> value
      value -> to_string(value)
    end
  end
end
