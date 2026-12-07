# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorSyncConcurrencyPolicyTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Import
  alias Backfill.Platform.ConnectorSyncConcurrencyPolicy
  alias Backfill.Repo
  alias Backfill.Resources.ImportJob
  alias Backfill.Test.TenantRecords

  import Backfill.TenantsFixtures

  setup do
    tenant = tenant_fixture()

    job =
      Import.create_import_job!(
        %{
          connector: "mercury",
          connection_id: "primary",
          stream: "bank_transactions",
          job_type: :manual,
          status: :pending,
          config: %{"source" => "native_connector"}
        },
        tenant: tenant.id,
        authorize?: false
      )

    %{tenant: tenant, job: job}
  end

  test "duplicate delivery cannot restart a job using a stale pending snapshot", %{
    tenant: tenant,
    job: job
  } do
    assert {:ok, started} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
    assert started.status == :running
    assert {:error, :running} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
    assert TenantRecords.get!(tenant.id, ImportJob, job.id).started_at == started.started_at

    Import.complete_import_job!(started, tenant: tenant.id, authorize?: false)
    assert {:error, :completed} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
  end

  test "cancelled and changed-authority jobs cannot start from a stale snapshot", %{
    tenant: tenant,
    job: job
  } do
    Import.cancel_import_job!(job, tenant: tenant.id, authorize?: false)
    assert {:error, :cancelled} = ConnectorSyncConcurrencyPolicy.start_import_job(job)

    fresh =
      Import.create_import_job!(
        %{
          connector: "mercury",
          connection_id: "secondary",
          stream: "credit_accounts",
          job_type: :manual,
          status: :pending,
          config: %{"source" => "native_connector"}
        },
        tenant: tenant.id,
        authorize?: false
      )

    Repo.with_tenant(tenant.id, fn ->
      fresh |> Ecto.Changeset.change(connection_id: "changed") |> Repo.update!()
    end)

    assert {:error, :import_job_authority_changed} =
             ConnectorSyncConcurrencyPolicy.start_import_job(fresh)
  end

  test "the persisted connection slot excludes another running stream", %{
    tenant: tenant,
    job: job
  } do
    assert {:ok, started} = ConnectorSyncConcurrencyPolicy.start_import_job(job)

    second =
      Import.create_import_job!(
        %{
          connector: "mercury",
          connection_id: "primary",
          stream: "credit_accounts",
          job_type: :manual,
          status: :pending,
          config: %{"source" => "native_connector"}
        },
        tenant: tenant.id,
        authorize?: false
      )

    assert {:blocked, %{scope: :connection, active_import_job_id: id}} =
             ConnectorSyncConcurrencyPolicy.start_import_job(second)

    assert id == started.id
    assert TenantRecords.get!(tenant.id, ImportJob, second.id).status == :pending
  end
end
