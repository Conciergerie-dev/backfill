# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.CronTenantScopeTest do
  use ExUnit.Case, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Swoosh.TestAssertions

  alias Backfill.{AccountsFixtures, ApiClients, Repo, Storage, TenantContext, TenantsFixtures}
  alias Backfill.Connectors.{Registry, Schedules}
  alias Backfill.Domains.{Banking, Finance, Import, Ledger, Notifications, Platform}
  alias Backfill.Privacy.DeletionManifest
  alias Backfill.Provenance.{RecurringInvoiceOccurrence, RecurringVendorBillOccurrence}
  alias Backfill.Resources.Finance.{Invoice, VendorBill}
  alias Backfill.Test.BankConnector

  alias Backfill.Workers.{
    BankTransactionRuleEvaluationWorker,
    CsvExportCleanupWorker,
    DigestScheduler,
    DigestWorker,
    FcSyncWorker,
    IdempotencyCleanupWorker,
    ImportSchedulerWorker,
    ImportWorker,
    QontoAttachmentImportWorker,
    QontoAutomationWorker,
    RecurringTemplateInstantiateWorker,
    RecurringTemplateScheduler,
    ScheduledImportReconcilerWorker,
    TenantDeletionCleanupWorker
  }

  alias Ecto.Adapters.SQL.Sandbox

  # Each configured cron must have an executable multi-tenant probe below. Adding
  # a name alone fails at probe/3; removing its enumeration fails on persisted work.
  @cron_workers [
    ImportSchedulerWorker,
    RecurringTemplateScheduler,
    CsvExportCleanupWorker,
    TenantDeletionCleanupWorker,
    IdempotencyCleanupWorker,
    ScheduledImportReconcilerWorker,
    FcSyncWorker,
    BankTransactionRuleEvaluationWorker,
    QontoAttachmentImportWorker,
    QontoAutomationWorker,
    DigestScheduler
  ]
  @config_path Path.expand("../../../../../config/config.exs", __DIR__)
  @moduletag :tmp_dir

  setup %{tmp_dir: root} do
    old =
      for key <- [Registry, :storage_backend, :local_storage_path],
          do: {key, Application.fetch_env(:backfill_core, key)}

    Application.put_env(:backfill_core, Registry, [
      {BankConnector, package_digest: String.duplicate("a", 64), source_revision: "cron-scope"}
    ])

    Application.put_env(:backfill_core, :storage_backend, :local)
    Application.put_env(:backfill_core, :local_storage_path, root)

    on_exit(fn ->
      Enum.each(old, fn
        {key, {:ok, value}} -> Application.put_env(:backfill_core, key, value)
        {key, :error} -> Application.delete_env(:backfill_core, key)
      end)
    end)

    :ok
  end

  test "every configured cron has a persisted-work scope probe" do
    config = Config.Reader.read!(@config_path, env: :prod)

    plugins =
      config |> Keyword.fetch!(:backfill_core) |> Keyword.fetch!(Oban) |> Keyword.fetch!(:plugins)

    {Oban.Plugins.Cron, opts} = Enum.find(plugins, &match?({Oban.Plugins.Cron, _}, &1))
    crontab = Keyword.fetch!(opts, :crontab)
    configured = crontab |> Enum.map(&elem(&1, 1)) |> Enum.uniq()
    assert Enum.sort(configured) == Enum.sort(@cron_workers)

    qonto_args =
      for {_expr, QontoAttachmentImportWorker, entry_opts} <- crontab,
          do: Keyword.get(entry_opts, :args)

    assert %{all_tenants: true} in qonto_args
    assert %{all_tenants: true, mode: "recheck"} in qonto_args
  end

  for worker <- @cron_workers do
    @worker worker
    test "#{inspect(worker)} processes persisted work from a fresh restricted process", %{
      tmp_dir: root
    } do
      with_companies(fn tenants -> probe(@worker, tenants, root) end)
    end
  end

  test "recurring invoice and bill children process once and reject a substituted tenant", %{
    tmp_dir: _root
  } do
    with_companies(fn [tenant, other] ->
      TenantsFixtures.create_default_chart(tenant.id)
      accounts = Ledger.list_canonical_accounts!(tenant: tenant.id, authorize?: false)

      vendor =
        Ledger.create_canonical_vendor!(
          %{
            tenant_id: tenant.id,
            name: "Synthetic vendor",
            source_system: "fixture",
            source_id: Ecto.UUID.generate(),
            currency: "USD"
          },
          tenant: tenant.id,
          authorize?: false
        )

      for {kind, occurrence, resource} <- [
            {:invoice, RecurringInvoiceOccurrence, Invoice},
            {:vendor_bill, RecurringVendorBillOccurrence, VendorBill}
          ] do
        slot = if kind == :invoice, do: "revenue", else: "expense"
        account = Enum.find(accounts, &(&1.slot == slot))
        payload = invoice_payload() |> Map.put("vendor_id", vendor.id)

        payload =
          Map.update!(payload, "lines", fn lines ->
            Enum.map(lines, &Map.put(&1, "account_id", account.id))
          end)

        template = template(tenant, kind, -60, payload)
        args = occurrence.job_args(template)
        wrong = Map.put(args, "tenant_id", other.id)
        assert {:error, _} = fresh(RecurringTemplateInstantiateWorker, wrong)
        assert [] = Ash.read!(resource, tenant: other.id, authorize?: false)
        assert :ok = fresh(RecurringTemplateInstantiateWorker, args)
        assert :ok = fresh(RecurringTemplateInstantiateWorker, args)
        assert [_] = Ash.read!(resource, tenant: tenant.id, authorize?: false)

        assert Finance.get_recurring_template!(template.id, tenant: tenant.id, authorize?: false).occurrence_count ==
                 1
      end
    end)
  end

  test "digest delivers only the selected tenant and records a real receipt outside transactions" do
    with_companies(fn [tenant, other] ->
      {recipient, _} = AccountsFixtures.add_user_to_tenant(tenant, role: :admin)
      {other_user, _} = AccountsFixtures.add_user_to_tenant(other, role: :admin)
      Process.put(:cron_fixture_users, [recipient.id, other_user.id])

      TenantsFixtures.create_default_chart(tenant.id)

      accounts =
        Ledger.list_canonical_accounts!(tenant: tenant.id, authorize?: false)
        |> Map.new(&{&1.slot, &1.id})

      Ledger.create_journal_entry!(
        %{
          tenant_id: tenant.id,
          entry_date: ~D[2026-07-01],
          status: :posted,
          lines: [
            %{line_number: 1, account_id: accounts["cash"], debit_amount: "42.37"},
            %{line_number: 2, account_id: accounts["revenue"], credit_amount: "42.37"}
          ]
        },
        tenant: tenant.id,
        authorize?: false
      )

      args = %{
        "tenant_id" => tenant.id,
        "digest_kind" => "weekly",
        "period_start" => "2026-06-29"
      }

      assert :ok = fresh(DigestWorker, args)

      assert_email_sent(fn email ->
        Enum.any?(email.to, fn {_, address} -> address == recipient.email end) and
          email.text_body =~ "Cash balance: 42.37 USD" and
          email.text_body =~ "Money in this week: +42.37 USD"
      end)

      other_email = other_user.email
      refute_email_sent(%{to: [{_, ^other_email}]})

      assert {:ok, _} =
               Notifications.get_digest_send(tenant.id, :weekly, ~D[2026-06-29],
                 tenant: tenant.id,
                 authorize?: false
               )

      assert [] = Notifications.list_digest_recipient_sends!(tenant: other.id, authorize?: false)
      assert {:cancel, :digest_already_sent} = fresh(DigestWorker, args)

      assert {:cancel, :tenant_not_found} =
               fresh(DigestWorker, Map.put(args, "tenant_id", Ecto.UUID.generate()))
    end)
  end

  defp probe(RecurringTemplateScheduler, tenants, _root) do
    templates = Enum.map(tenants, &template(&1, :invoice, -60))
    future = template(hd(tenants), :invoice, 3600)
    assert :ok = fresh(RecurringTemplateScheduler)

    for template <- templates do
      assert_enqueued(
        worker: RecurringTemplateInstantiateWorker,
        args: RecurringInvoiceOccurrence.job_args(template)
      )
    end

    refute_enqueued(
      worker: RecurringTemplateInstantiateWorker,
      args: %{"template_id" => future.id}
    )
  end

  defp probe(FcSyncWorker, [due, recent], _root) do
    [_due_account, recent_account] =
      for tenant <- [due, recent] do
        Banking.create_bank_account!(
          %{
            tenant_id: tenant.id,
            source_system: "stripe_financial_connections",
            source_id: "fca_#{Ecto.UUID.generate()}",
            institution_name: "Synthetic bank",
            name: "Checking",
            account_type: "checking",
            currency: "USD",
            status: :active
          },
          tenant: tenant.id,
          authorize?: false
        )
      end

    Repo.with_tenant(recent.id, fn ->
      Repo.query!("UPDATE finance_bank_accounts SET last_import_at = now() WHERE id = $1", [
        Ecto.UUID.dump!(recent_account.id)
      ])
    end)

    assert :ok = fresh(FcSyncWorker, %{"sync_all_tenants" => true})
    assert_enqueued(worker: FcSyncWorker, args: %{"tenant_id" => due.id, "sync_all" => true})
    refute_enqueued(worker: FcSyncWorker, args: %{"tenant_id" => recent.id, "sync_all" => true})
    # The fix must not grant global banking reads.
    assert Repo.with_cross_tenant_lookup(fn ->
             Repo.query!(
               "SELECT id FROM finance_bank_accounts WHERE tenant_id IN ($1, $2)",
               Enum.map([due.id, recent.id], &Ecto.UUID.dump!/1)
             ).rows
           end) == []
  end

  defp probe(ImportSchedulerWorker, tenants, _root) do
    jobs =
      for tenant <- tenants do
        connection = connection(tenant)
        assert {:ok, 1} = Schedules.reconcile(connection)
        [job] = scheduled(connection)

        Import.configure_import_schedule!(
          job,
          %{next_run_at: DateTime.add(DateTime.utc_now(), -60, :second)},
          tenant: tenant.id,
          authorize?: false
        )
      end

    assert :ok = fresh(ImportSchedulerWorker)

    for job <- jobs do
      assert_enqueued(
        worker: ImportWorker,
        args: %{"tenant_id" => job.tenant_id, "import_job_id" => job.id}
      )

      assert Import.get_import_job!(job.id, tenant: job.tenant_id, authorize?: false).status ==
               :pending
    end
  end

  defp probe(ScheduledImportReconcilerWorker, tenants, _root) do
    connections = Enum.map(tenants, &connection/1)
    assert :ok = fresh(ScheduledImportReconcilerWorker)

    for connection <- connections do
      assert [job] = scheduled(connection)
      assert job.config["nativeConnectionId"] == connection.id
    end
  end

  defp probe(BankTransactionRuleEvaluationWorker, tenants, _root) do
    assert :ok = fresh(BankTransactionRuleEvaluationWorker, %{"evaluate_all_tenants" => true})

    for tenant <- tenants do
      args = %{"tenant_id" => tenant.id, "evaluate_pending" => true}
      assert_enqueued(worker: BankTransactionRuleEvaluationWorker, args: args)
      assert :ok = fresh(BankTransactionRuleEvaluationWorker, args)
    end

    assert {:cancel, :tenant_not_found} =
             fresh(
               BankTransactionRuleEvaluationWorker,
               %{"tenant_id" => Ecto.UUID.generate(), "evaluate_pending" => true}
             )
  end

  defp probe(QontoAutomationWorker, tenants, _root) do
    assert :ok = fresh(QontoAutomationWorker, %{"all_tenants" => true})

    for tenant <- tenants do
      args = %{"tenant_id" => tenant.id}
      assert_enqueued(worker: QontoAutomationWorker, args: args)
      assert :ok = fresh(QontoAutomationWorker, args)
    end

    assert {:cancel, :tenant_not_found} =
             fresh(QontoAutomationWorker, %{"tenant_id" => Ecto.UUID.generate()})
  end

  defp probe(QontoAttachmentImportWorker, tenants, _root) do
    for tenant <- tenants do
      Platform.create_connection!(
        %{
          connector: "qonto",
          connection_id: Ecto.UUID.generate(),
          label: "Cron scope Qonto fixture"
        },
        tenant: tenant.id,
        authorize?: false
      )
    end

    assert :ok = fresh(QontoAttachmentImportWorker, %{"all_tenants" => true})

    for tenant <- tenants do
      args = %{"tenant_id" => tenant.id}
      assert_enqueued(worker: QontoAttachmentImportWorker, args: args)
      assert :ok = fresh(QontoAttachmentImportWorker, args)
    end

    assert {:cancel, :tenant_not_found} =
             fresh(QontoAttachmentImportWorker, %{"tenant_id" => Ecto.UUID.generate()})

    assert :ok =
             fresh(QontoAttachmentImportWorker, %{"all_tenants" => true, "mode" => "recheck"})

    for tenant <- tenants do
      args = %{"tenant_id" => tenant.id, "mode" => "recheck"}
      assert_enqueued(worker: QontoAttachmentImportWorker, args: args)
      assert :ok = fresh(QontoAttachmentImportWorker, args)
    end

    assert {:cancel, :tenant_not_found} =
             fresh(QontoAttachmentImportWorker, %{
               "tenant_id" => Ecto.UUID.generate(),
               "mode" => "recheck"
             })
  end

  defp probe(CsvExportCleanupWorker, tenants, root) do
    for tenant <- tenants do
      Platform.create_destination!(
        %{
          tenant_id: tenant.id,
          destination_type: "csv_export",
          config: %{"base_dir" => root, "retention_days" => 7}
        },
        tenant: tenant.id,
        authorize?: false
      )

      path = Path.join([root, tenant.id, "expired.csv"])
      File.mkdir_p!(Path.dirname(path))
      File.write!(path, "synthetic")
      File.touch!(path, {{2000, 1, 1}, {0, 0, 0}})
      File.write!(Path.join([root, tenant.id, "keep.csv"]), "retained")
    end

    assert :ok = fresh(CsvExportCleanupWorker)

    for tenant <- tenants do
      refute File.exists?(Path.join([root, tenant.id, "expired.csv"]))
      assert File.read!(Path.join([root, tenant.id, "keep.csv"])) == "retained"
    end
  end

  defp probe(TenantDeletionCleanupWorker, tenants, _root) do
    manifests =
      for tenant <- tenants do
        {:ok, key} =
          Storage.put_upload(tenant.id, Ecto.UUID.generate(), "synthetic.pdf", "synthetic")

        manifest = %DeletionManifest{
          id: Ecto.UUID.generate(),
          tenant_id: tenant.id,
          kind: "files",
          storage: Storage.deletion_location(),
          storage_keys: [key]
        }

        Repo.with_tenant(tenant.id, fn -> Repo.insert!(manifest) end)
      end

    assert :ok = fresh(TenantDeletionCleanupWorker)

    for manifest <- manifests do
      args = %{"deletion_id" => manifest.id, "scope_id" => manifest.tenant_id}
      assert_enqueued(worker: TenantDeletionCleanupWorker, args: args)

      assert :ok =
               fresh(TenantDeletionCleanupWorker, Map.put(args, "scope_id", Ecto.UUID.generate()))

      assert {:ok, "synthetic"} = Storage.get_upload(hd(manifest.storage_keys))
      assert :ok = fresh(TenantDeletionCleanupWorker, args)
      assert {:error, :enoent} = Storage.get_upload(hd(manifest.storage_keys))
    end
  end

  defp probe(IdempotencyCleanupWorker, tenants, _root) do
    records =
      for tenant <- tenants do
        token = ApiClients.generate_token()

        {:ok, client} =
          ApiClients.create_api_client(%{
            name: "Cron fixture",
            tenant_id: tenant.id,
            token_hash: token.token_hash,
            token_prefix: token.token_prefix,
            scopes: ["finance:read"]
          })

        request = %{
          request_hash: :crypto.hash(:sha256, "synthetic"),
          method: "POST",
          path: "/test"
        }

        assert {:ok, {:started, record}} =
                 ApiClients.claim_idempotency_key(
                   tenant.id,
                   client.id,
                   Ecto.UUID.generate(),
                   request
                 )

        Repo.with_tenant(tenant.id, fn ->
          record
          |> Ecto.Changeset.change(expires_at: DateTime.add(DateTime.utc_now(), -60, :second))
          |> Repo.update!()
        end)
      end

    assert :ok = fresh(IdempotencyCleanupWorker)

    for record <- records do
      refute Repo.with_tenant(record.tenant_id, fn -> Repo.get(record.__struct__, record.id) end)
    end
  end

  defp probe(DigestScheduler, tenants, _root) do
    for tenant <- tenants do
      Platform.update_tenant_admin_settings!(tenant, %{timezone: "UTC"},
        tenant: tenant.id,
        authorize?: false
      )
    end

    assert :ok =
             fresh_process(fn ->
               DigestScheduler.enqueue_due_digests(~U[2026-10-09 07:30:00Z])
             end)

    for tenant <- tenants do
      assert_enqueued(
        worker: DigestWorker,
        args: %{"tenant_id" => tenant.id, "digest_kind" => "daily"}
      )
    end
  end

  defp fresh(worker, args \\ %{}) do
    fresh_process(fn ->
      worker.perform(%Oban.Job{args: args, attempt: 2, max_attempts: 3})
    end)
  end

  defp fresh_process(fun) do
    fixture_owner = self()

    # Task ancestry also routes Swoosh's test delivery back to the test process.
    task =
      Task.async(fn ->
        refute self() == fixture_owner
        with_fresh_connection(fun)
      end)

    try do
      Task.await(task, 30_000)
    after
      Task.shutdown(task, :brutal_kill)
    end
  end

  defp with_fresh_connection(fun) do
    :ok = Sandbox.checkout(Repo, sandbox: false)

    try do
      assert is_nil(TenantContext.current())
      assert is_nil(Repo.current_tenant_id())
      refute Repo.in_transaction?()

      Backfill.DataCase.with_rls_role(fn ->
        assert Repo.query!(
                 "SELECT rolsuper, rolbypassrls FROM pg_roles WHERE rolname = current_user"
               ).rows ==
                 [[false, false]]

        fun.()
      end)
    after
      TenantContext.clear()
      Sandbox.checkin(Repo)
    end
  end

  defp with_companies(fun) do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    tenants = for _ <- 1..2, do: TenantsFixtures.tenant_fixture()

    try do
      Backfill.DataCase.with_rls_role(fn -> fun.(tenants) end)
    after
      for tenant <- tenants do
        Repo.with_tenant(tenant.id, fn ->
          Repo.query!(
            "DELETE FROM oban_jobs WHERE args->>'tenant_id' = $1 OR meta->>'tenant_id' = $1 OR args->>'scope_id' = $1",
            [tenant.id]
          )

          Repo.query!("DELETE FROM tenant_deletion_manifests WHERE tenant_id = $1", [
            Ecto.UUID.dump!(tenant.id)
          ])

          Repo.query!("DELETE FROM tenants WHERE id = $1", [Ecto.UUID.dump!(tenant.id)])
        end)
      end

      for user_id <- Process.get(:cron_fixture_users, []) do
        Repo.query!("DELETE FROM users WHERE id = $1", [Ecto.UUID.dump!(user_id)])
      end

      TenantContext.clear()
      Sandbox.checkin(Repo)
    end
  end

  defp connection(tenant) do
    Platform.create_connection!(
      %{
        connector: "native_boundary_bank",
        connection_id: Ecto.UUID.generate(),
        label: "Cron scope fixture",
        sync_settings: %{"bank_transactions" => %{"enabled" => true, "schedule" => "* * * * *"}}
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp scheduled(connection) do
    Import.list_scheduled_for_connection!(connection.connector, connection.connection_id,
      tenant: connection.tenant_id,
      authorize?: false
    )
  end

  defp template(tenant, kind, seconds, payload \\ invoice_payload()) do
    Finance.create_recurring_template!(
      %{
        name: "Cron scope fixture",
        entity_type: kind,
        mode: :scheduled,
        schedule: "* * * * *",
        next_run_at: DateTime.add(DateTime.utc_now(), seconds, :second),
        payload: payload
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp invoice_payload do
    %{
      "currency" => "USD",
      "total_amount" => "10",
      "lines" => [
        %{
          "amount" => "10",
          "description" => "Synthetic item",
          "line_key" => "line",
          "line_ref" => "line"
        }
      ]
    }
  end
end
