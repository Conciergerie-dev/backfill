# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.FcSyncWorkerCrossTenantTest do
  @moduledoc """
  Tests the cross-tenant lookup path in FcSyncWorker.

  The `sync_all_tenants` perform path calls `list_tenants_with_fc_accounts/0`
  which uses `Repo.with_cross_tenant_lookup/1` to query active FC-linked
  bank accounts across all tenants without RLS filtering. Discovery is based
  on `finance_bank_accounts` (the source of truth for what's linked), not
  `tenant_connections` — FC sessions live on the platform Stripe account, so
  no per-tenant credential row is ever created.
  """
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.Domains.Banking
  alias Backfill.Repo
  alias Backfill.Workers.FcSyncWorker

  import Backfill.TenantsFixtures

  defp create_fc_bank_account(tenant, opts \\ []) do
    account =
      Banking.create_bank_account!(
        %{
          tenant_id: tenant.id,
          source_system: "stripe_financial_connections",
          source_id: "fca_test_#{System.unique_integer([:positive])}",
          institution_name: "Test Bank",
          name: "FC Checking",
          account_type: "checking",
          currency: "USD",
          status: Keyword.get(opts, :status, :active)
        },
        tenant: tenant.id,
        authorize?: false
      )

    case Keyword.fetch(opts, :last_import_at) do
      {:ok, last_import_at} ->
        account
        |> Ash.Changeset.for_update(:update, %{last_import_at: last_import_at})
        |> Ash.update!(tenant: tenant.id, authorize?: false)

      :error ->
        account
    end
  end

  defp create_manual_bank_account(tenant) do
    Banking.create_bank_account!(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "manual_#{System.unique_integer([:positive])}",
        institution_name: "Manual Bank",
        name: "Manual Checking",
        account_type: "checking",
        currency: "USD",
        status: :active
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  describe "sync_all_tenants perform (cross-tenant account discovery)" do
    test "enqueues per-tenant sync jobs for tenants with active FC bank accounts" do
      tenant = tenant_fixture()
      Repo.put_tenant(tenant.id)
      create_fc_bank_account(tenant)

      Repo.clear_tenant()

      assert :ok = perform_job(FcSyncWorker, %{sync_all_tenants: true})

      assert_enqueued(
        worker: FcSyncWorker,
        args: %{tenant_id: tenant.id, sync_all: true, trigger_source: "cron"}
      )
    end

    test "does not enqueue jobs for tenants without FC bank accounts" do
      tenant = tenant_fixture()
      Repo.put_tenant(tenant.id)
      create_manual_bank_account(tenant)

      Repo.clear_tenant()

      assert :ok = perform_job(FcSyncWorker, %{sync_all_tenants: true})

      refute_enqueued(worker: FcSyncWorker, args: %{tenant_id: tenant.id, sync_all: true})
    end

    test "does not enqueue jobs for inactive FC bank accounts" do
      tenant = tenant_fixture()
      Repo.put_tenant(tenant.id)
      create_fc_bank_account(tenant, status: :inactive)

      Repo.clear_tenant()

      assert :ok = perform_job(FcSyncWorker, %{sync_all_tenants: true})

      refute_enqueued(worker: FcSyncWorker, args: %{tenant_id: tenant.id, sync_all: true})
    end

    test "does not enqueue jobs for recently imported FC bank accounts" do
      tenant = tenant_fixture()
      Repo.put_tenant(tenant.id)
      create_fc_bank_account(tenant, last_import_at: DateTime.add(DateTime.utc_now(), -23, :hour))

      Repo.clear_tenant()

      assert :ok = perform_job(FcSyncWorker, %{sync_all_tenants: true})

      refute_enqueued(worker: FcSyncWorker, args: %{tenant_id: tenant.id, sync_all: true})
    end

    test "enqueues when a tenant has at least one stale FC bank account" do
      tenant = tenant_fixture()
      Repo.put_tenant(tenant.id)
      create_fc_bank_account(tenant, last_import_at: DateTime.add(DateTime.utc_now(), -2, :hour))
      create_fc_bank_account(tenant, last_import_at: DateTime.add(DateTime.utc_now(), -3, :day))

      Repo.clear_tenant()

      assert :ok = perform_job(FcSyncWorker, %{sync_all_tenants: true})

      assert_enqueued(worker: FcSyncWorker, args: %{tenant_id: tenant.id, sync_all: true})
    end

    test "discovers FC accounts across multiple tenants" do
      tenant_a = tenant_fixture()
      tenant_b = tenant_fixture()

      Repo.put_tenant(tenant_a.id)
      create_fc_bank_account(tenant_a)

      Repo.put_tenant(tenant_b.id)
      create_fc_bank_account(tenant_b)

      Repo.clear_tenant()

      assert :ok = perform_job(FcSyncWorker, %{sync_all_tenants: true})

      assert_enqueued(worker: FcSyncWorker, args: %{tenant_id: tenant_a.id, sync_all: true})
      assert_enqueued(worker: FcSyncWorker, args: %{tenant_id: tenant_b.id, sync_all: true})
    end

    test "deduplicates tenants with multiple FC bank accounts" do
      tenant = tenant_fixture()
      Repo.put_tenant(tenant.id)
      create_fc_bank_account(tenant)
      create_fc_bank_account(tenant)

      Repo.clear_tenant()

      assert :ok = perform_job(FcSyncWorker, %{sync_all_tenants: true})

      tenant_id = tenant.id

      jobs =
        all_enqueued(worker: FcSyncWorker)
        |> Enum.filter(
          &match?(
            %{args: %{"tenant_id" => ^tenant_id, "sync_all" => true}},
            &1
          )
        )

      assert length(jobs) == 1
    end
  end
end
