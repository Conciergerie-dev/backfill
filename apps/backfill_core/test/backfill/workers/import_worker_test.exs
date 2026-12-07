# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.ImportWorkerTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Import
  alias Backfill.Platform.ConnectorSyncRetryPolicy
  alias Backfill.Resources.ImportJob
  alias Backfill.Workers.ImportWorker

  setup do
    %{tenant: create_tenant()}
  end

  describe "retry policy" do
    test "uses connector sync backoff defaults" do
      assert ImportWorker.backoff(%Oban.Job{attempt: 1, max_attempts: 3}) == 60
      assert ImportWorker.backoff(%Oban.Job{attempt: 2, max_attempts: 3}) == 300
      assert ImportWorker.backoff(%Oban.Job{attempt: 3, max_attempts: 3}) == 300
    end

    test "classifies retryable and terminal connector failures" do
      refute ConnectorSyncRetryPolicy.retryable?(:api_key_not_found)
      refute ConnectorSyncRetryPolicy.retryable?({:unsupported_connector, "unknown_system"})

      refute ConnectorSyncRetryPolicy.retryable?(%{
               message: "Provider unauthorized",
               retryable: false
             })

      assert ConnectorSyncRetryPolicy.retryable?("provider timeout")

      assert ConnectorSyncRetryPolicy.retryable?(%{
               message: "Provider rate limited",
               retryable: true
             })

      refute ConnectorSyncRetryPolicy.retryable?(%{
               message: "Provider timeout was rejected",
               error_class: "validation"
             })

      refute ConnectorSyncRetryPolicy.retryable?(%{
               message: "Provider timeout needs authorization",
               error_class: "auth"
             })

      refute ConnectorSyncRetryPolicy.retryable?(%{
               message: "Provider retry mismatch",
               error_class: "auth",
               retryable: true
             })

      assert ConnectorSyncRetryPolicy.retryable?(%{
               message: "Provider retry budget",
               error_class: "server_error"
             })

      refute ConnectorSyncRetryPolicy.terminal?("provider timeout", %ImportJob{
               error_count: 1,
               max_retries: 3
             })

      assert ConnectorSyncRetryPolicy.terminal?("provider timeout", %ImportJob{
               error_count: 3,
               max_retries: 3
             })
    end

    test "uses structured provider retry metadata" do
      reason = %{
        message: "Provider rate limited",
        retryable: true,
        error_class: "rate_limited",
        provider_status: 429,
        retry_after_ms: 90_000
      }

      details =
        ConnectorSyncRetryPolicy.error_details(reason, %ImportJob{
          connector: "stripe",
          stream: "invoices",
          job_type: :manual,
          error_count: 0,
          max_retries: 3
        })

      assert details["errorClass"] == "rate_limited"
      assert details["providerStatus"] == 429
      assert details["retryable"] == true
      assert details["retryAfterMs"] == 90_000
      assert details["retry"]["retryable"] == true
      assert details["retry"]["nextRetryInSeconds"] == 90
      assert ConnectorSyncRetryPolicy.retry_after_seconds(reason) == 90
    end
  end

  describe "persisted job admission" do
    test "unknown jobs cannot be executed", %{tenant: tenant} do
      assert {:cancel, :job_not_found} =
               ImportWorker.perform(%Oban.Job{
                 args: %{
                   "import_job_id" => Ecto.UUID.generate(),
                   "tenant_id" => tenant.id
                 }
               })
    end

    test "terminal and scheduled jobs are not restarted", %{tenant: tenant} do
      for status <- [:cancelled, :completed, :scheduled] do
        job =
          Import.create_import_job!(
            %{
              connector: "retired",
              connection_id: "primary",
              stream: "records",
              status: status
            },
            tenant: tenant.id,
            authorize?: false
          )

        assert {:cancel, ^status} =
                 ImportWorker.perform(%Oban.Job{
                   args: %{
                     "import_job_id" => job.id,
                     "tenant_id" => tenant.id
                   }
                 })

        assert Import.get_import_job!(job.id, tenant: tenant.id, authorize?: false).status ==
                 status
      end
    end

    test "a job cannot be claimed through another tenant", %{tenant: tenant} do
      other = create_tenant()

      job =
        Import.create_import_job!(
          %{
            connector: "retired",
            connection_id: "primary",
            stream: "records"
          },
          tenant: tenant.id,
          authorize?: false
        )

      assert {:cancel, :job_not_found} =
               ImportWorker.perform(%Oban.Job{
                 args: %{
                   "import_job_id" => job.id,
                   "tenant_id" => other.id
                 }
               })

      assert Import.get_import_job!(job.id, tenant: tenant.id, authorize?: false).status ==
               :pending
    end

    test "unregistered import authority is rejected without invoking a provider", %{
      tenant: tenant
    } do
      job =
        Import.create_import_job!(
          %{
            connector: "retired",
            connection_id: "primary",
            stream: "records",
            config: %{"source" => "connector_sdk"}
          },
          tenant: tenant.id,
          authorize?: false
        )

      assert {:cancel, _reason} =
               ImportWorker.perform(%Oban.Job{
                 args: %{
                   "import_job_id" => job.id,
                   "tenant_id" => tenant.id
                 }
               })

      reloaded = Import.get_import_job!(job.id, tenant: tenant.id, authorize?: false)
      assert reloaded.status == :cancelled
      assert reloaded.items_imported == 0
      assert reloaded.config == job.config
    end
  end

  defp create_tenant, do: Backfill.TenantsFixtures.tenant_fixture()
end
