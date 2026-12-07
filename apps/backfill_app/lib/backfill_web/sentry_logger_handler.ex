# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SentryLoggerHandler do
  @moduledoc """
  Configures the single Sentry logger handler used in production.

  Sentry's Logs support auto-attaches `:sentry_log_handler`; updating that handler
  preserves error-level Logger issue capture without adding a second Logs backend.
  """

  @handler_id :sentry_log_handler

  @config %{
    metadata: [
      :file,
      :line,
      :request_id,
      :tenant_id,
      :workflow,
      :reason,
      :quarantine_id,
      :source_system,
      :source_id,
      :error_summary,
      :validation_fields
    ],
    capture_log_messages: true,
    level: :error,
    excluded_domains: [:bandit, :phoenix],
    rate_limiting: [max_events: 50, interval: 60_000]
  }

  @spec configure() :: :ok | {:error, term()}
  def configure do
    case :logger.get_handler_config(@handler_id) do
      {:ok, _config} ->
        :logger.update_handler_config(@handler_id, :config, @config)

      {:error, {:not_found, _handler_id}} ->
        :logger.add_handler(@handler_id, Sentry.LoggerHandler, %{config: @config})

      {:error, reason} ->
        {:error, reason}
    end
  end

  @spec config() :: map()
  def config, do: @config
end
