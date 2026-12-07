# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SentryReportingTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias BackfillWeb.SentryReporting
  alias Sentry.Integrations.Oban.ErrorReporter

  describe "report_oban_error?/2" do
    test "allows Sentry's Oban reporter to capture final attempts only" do
      Sentry.Test.start_collecting_sentry_reports()

      config = [should_report_error_callback: &SentryReporting.report_oban_error?/2]

      job = %Oban.Job{
        id: 1,
        worker: "Backfill.Workers.FcSyncWorker",
        queue: "bank_sync",
        state: "retryable",
        args: %{},
        meta: %{},
        tags: [],
        attempt: 1,
        max_attempts: 2
      }

      report_oban_exception(job, config)

      assert [] = Sentry.Test.pop_sentry_reports()

      report_oban_exception(%{job | id: 2, attempt: 2, state: "discarded"}, config)

      assert [_event] = Sentry.Test.pop_sentry_reports()
    end
  end

  describe "handle_event/4" do
    test "reports quarantine creation with category reason grouping" do
      Sentry.Test.start_collecting_sentry_reports()

      SentryReporting.handle_event(
        [:backfill, :quarantine, :created],
        %{count: 1},
        %{
          record_id: "qr_123",
          tenant_id: "tenant_123",
          workflow: "stripe.invoice_paid",
          reason: "validation_error",
          status: :open
        },
        nil
      )

      assert [event] = Sentry.Test.pop_sentry_reports()
      assert event.message.formatted == "Quarantine record created"
      assert event.level == :warning
      assert event.fingerprint == ["quarantine", "stripe.invoice_paid", "validation_error"]
      assert event.tags["signal"] == "quarantine"
      assert event.tags["workflow"] == "stripe.invoice_paid"
      assert event.tags["reason"] == "validation_error"
      assert event.extra.quarantine_record_id == "qr_123"
      assert event.extra.tenant_id == "tenant_123"
      assert event.extra.status == :open
      assert event.extra.reason == "validation_error"
    end

    test "buckets noisy quarantine reasons while preserving the full reason" do
      Sentry.Test.start_collecting_sentry_reports()

      reason = "%RuntimeError{message: \"upstream rejected invoice inv_123\"}"

      SentryReporting.handle_event(
        [:backfill, :quarantine, :created],
        %{count: 1},
        %{
          record_id: "qr_456",
          tenant_id: "tenant_456",
          workflow: "extension.http",
          reason: reason,
          status: :open
        },
        nil
      )

      assert [event] = Sentry.Test.pop_sentry_reports()
      assert event.fingerprint == ["quarantine", "extension.http", "other"]
      assert event.tags["reason"] == reason
      assert event.extra.reason == reason
    end

    test "reports connection health transitions" do
      Sentry.Test.start_collecting_sentry_reports()

      SentryReporting.handle_event(
        [:backfill, :connection_health, :transition],
        %{count: 1},
        %{
          tenant_id: "tenant_123",
          connection_id: "conn_123",
          connection_name: "QuickBooks",
          connector: "quickbooks",
          status: :unhealthy,
          consecutive_failures: 5,
          last_error_class: "api_error"
        },
        nil
      )

      assert [event] = Sentry.Test.pop_sentry_reports()
      assert event.message.formatted == "Connection health transition: unhealthy"
      assert event.level == :error
      assert event.fingerprint == ["connection-health", "unhealthy", "quickbooks"]
      assert event.tags["signal"] == "connection_health"
      assert event.tags["connector"] == "quickbooks"
      assert event.tags["status"] == "unhealthy"
      assert event.extra.tenant_id == "tenant_123"
      assert event.extra.connection_id == "conn_123"
      assert event.extra.connection_name == "QuickBooks"
      assert event.extra.consecutive_failures == 5
      assert event.extra.last_error_class == "api_error"
    end

    test "keeps telemetry handler attached after poisoned metadata" do
      Sentry.Test.start_collecting_sentry_reports()
      SentryReporting.attach()

      log =
        capture_log(fn ->
          :telemetry.execute(
            [:backfill, :quarantine, :created],
            %{count: 1},
            %{
              record_id: "qr_bad",
              tenant_id: "tenant_bad",
              workflow: %{not: "stringable"},
              reason: "validation_error",
              status: :open
            }
          )
        end)

      assert log =~ "Failed to report acute operational telemetry to Sentry"

      :telemetry.execute(
        [:backfill, :quarantine, :created],
        %{count: 1},
        %{
          record_id: "qr_good",
          tenant_id: "tenant_good",
          workflow: "stripe.invoice_paid",
          reason: "validation_error",
          status: :open
        }
      )

      assert [event] = Sentry.Test.pop_sentry_reports()
      assert event.extra.quarantine_record_id == "qr_good"
    end
  end

  defp report_oban_exception(job, config) do
    ErrorReporter.handle_event(
      [:oban, :job, :exception],
      %{},
      %{
        job: job,
        kind: :error,
        reason: %RuntimeError{message: "sync failed"},
        stacktrace: []
      },
      config
    )
  end
end
