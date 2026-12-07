# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SentryLogsConfigTest do
  use ExUnit.Case, async: true

  alias BackfillWeb.SentryLoggerHandler

  test "external logs and integrations are disabled by default" do
    refute Application.fetch_env!(:sentry, :enable_logs)
    assert Application.fetch_env!(:sentry, :integrations) == []
    refute BackfillWeb.SentryReporting.enabled?()

    assert {:error, {:not_found, :sentry_log_handler}} =
             :logger.get_handler_config(:sentry_log_handler)

    refute Enum.any?(:telemetry.list_handlers([:backfill, :quarantine, :created]), fn handler ->
             handler.id == {BackfillWeb.SentryReporting, :acute_ops}
           end)
  end

  test "sentry logger handler preserves error log issue capture metadata" do
    config = SentryLoggerHandler.config()

    assert config.capture_log_messages == true
    assert config.level == :error
    assert config.rate_limiting == [max_events: 50, interval: 60_000]
    assert :tenant_id in config.metadata
    assert :workflow in config.metadata
    assert :quarantine_id in config.metadata
    assert :phoenix in config.excluded_domains
    assert :bandit in config.excluded_domains
  end
end
