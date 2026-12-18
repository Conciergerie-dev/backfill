# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.QontoAttachmentImportWorkerTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.TenantsFixtures
  alias Backfill.Workers.QontoAttachmentImportWorker

  test "the cross-tenant run enqueues one job per tenant" do
    tenant = TenantsFixtures.tenant_fixture()
    assert :ok = perform_job(QontoAttachmentImportWorker, %{all_tenants: true})
    assert_enqueued(worker: QontoAttachmentImportWorker, args: %{"tenant_id" => tenant.id})
  end

  test "a tenant without a Qonto connection has nothing to bring in" do
    tenant = TenantsFixtures.tenant_fixture()
    assert :ok = perform_job(QontoAttachmentImportWorker, %{tenant_id: tenant.id})
    refute_enqueued(worker: QontoAttachmentImportWorker, args: %{"tenant_id" => tenant.id})
  end
end
