# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.ImportsTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.TenantsFixtures

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Connectors.{ExecutionLease, Imports, Registry}
  alias Backfill.Domains.{Banking, Import, Ledger, Platform}
  alias Backfill.Finance.{BankTransactionMutationService, BankTransactionSuccessorService}
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Platform.{ConnectorSyncConcurrencyPolicy, HttpAllowlist, TenantHttpBudget}
  alias Backfill.Resources.CanonicalMutation
  alias Backfill.TenantContext
  alias Backfill.Test.BankConnector
  alias Backfill.Workers.{ImportWorker, RunPoliciesWorker}

  @stream "bank_transactions"

  setup do
    original_registry = Application.get_env(:backfill_core, Registry, [])
    original_http = Application.get_env(:backfill_core, HttpAllowlist, [])

    Application.put_env(:backfill_core, Registry, [
      {BankConnector,
       package_digest: String.duplicate("a", 64), source_revision: "fixture-revision"}
    ])

    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn _host -> [{93, 184, 216, 34}] end
    )

    on_exit(fn ->
      Application.put_env(:backfill_core, Registry, original_registry)
      Application.put_env(:backfill_core, HttpAllowlist, original_http)
    end)

    TenantHttpBudget.reset()
    tenant = tenant_fixture()
    %{tenant: tenant, connection: connection(tenant)}
  end

  test "imports ordered dependencies, stamps source authority and replays existing records",
       context do
    account = account()
    account = put_in(account, ["payload", "source_system"], "forged_provider")

    account =
      put_in(account, ["payload", "metadata"], %{
        "backfill" => %{"provenance" => %{"canonicalConnectionId" => Ecto.UUID.generate()}}
      })

    body = page([account, transaction(), %{"skip" => "pending_provider_transaction"}], "cursor-1")
    job = started_job(context)

    assert {:ok, completed} =
             run(job, context.tenant, fn options ->
               refute Repo.in_transaction?()
               refute Repo.checked_out?()
               assert options[:params] == %{}
               body
             end)

    assert completed.status == :completed
    assert completed.items_imported == 2
    assert completed.items_skipped == 1

    assert [%{"outcomes" => [_, _, %{"reason" => "pending_provider_transaction"}]}] =
             completed.config_snapshot["nativePages"]

    assert [bank_account] =
             Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    assert [bank_transaction] =
             Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)

    assert bank_account.source_system == "native_boundary_provider"
    assert bank_transaction.bank_account_id == bank_account.id

    assert bank_account.metadata["backfill"]["provenance"]["canonicalConnectionId"] ==
             context.connection.id

    assert bank_transaction.source_id == "transaction-1"
    assert Decimal.equal?(bank_transaction.amount, "12.34")

    excluded =
      Banking.exclude_bank_transaction!(bank_transaction, %{reason: "Owner reviewed"},
        tenant: context.tenant.id,
        authorize?: false
      )

    Banking.update_bank_transaction!(
      excluded,
      %{metadata: Map.put(excluded.metadata, "owner_review_note", "Reviewed original import")},
      tenant: context.tenant.id,
      authorize?: false
    )

    replay_job = started_job(context)

    assert {:ok, _completed} =
             run(replay_job, context.tenant, fn options ->
               assert options[:params] == %{"after" => "cursor-1"}

               injected =
                 put_in(transaction(), ["payload", "metadata"], %{
                   "bank_mutation_attempt_id" => "forged-attempt",
                   "backfill" => %{"provenance" => %{"canonicalConnectionId" => "forged-owner"}}
                 })

               page([account(), injected], "cursor-1")
             end)

    assert [%{id: account_id}] =
             Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    assert account_id == bank_account.id

    assert [%{id: transaction_id, status: :excluded, excluded_reason: "Owner reviewed"}] =
             Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)

    assert transaction_id == excluded.id

    reimported =
      Banking.get_bank_transaction!(transaction_id, tenant: context.tenant.id, authorize?: false)

    assert reimported.metadata["owner_review_note"] == "Reviewed original import"
    refute Map.has_key?(reimported.metadata, "bank_mutation_attempt_id")
    assert reimported.metadata["nativeMetadata"]["bank_mutation_attempt_id"] == "forged-attempt"

    assert reimported.metadata["backfill"]["provenance"]["canonicalConnectionId"] ==
             context.connection.id
  end

  test "skip evidence persists with the checkpoint without becoming outcome authority", context do
    evidence = %{
      "sourceId" => "skipped-transaction",
      "documentType" => "bank_transaction",
      "status" => "provider-status"
    }

    skip = %{"skip" => "mercury_status_cancelled", "skip_evidence" => evidence}

    assert {:ok, completed} =
             run(started_job(context), context.tenant, fn _ ->
               page([account(), skip, %{"skip" => "legacy_skip"}], "after-skips")
             end)

    assert completed.items_imported == 1
    assert completed.items_skipped == 2
    [%{"outcomes" => [_, with_evidence, legacy]}] = completed.config_snapshot["nativePages"]

    assert with_evidence == %{
             "status" => "skipped",
             "reason" => "mercury_status_cancelled",
             "sourceEvidence" => evidence
           }

    assert legacy == %{"status" => "skipped", "reason" => "legacy_skip"}
    assert {:ok, %{cursor_value: "after-skips"}} = cursor(context)
  end

  test "invalid skip evidence prevents every record and checkpoint in the page", context do
    invalid_skips =
      Enum.map(~w(atom_keys date_struct tuple list), fn kind ->
        %{"skip" => "unsupported_record", "skip_evidence_kind" => kind}
      end) ++
        [
          %{
            "skip" => "unsupported_record",
            "skip_evidence" => %{"large" => String.duplicate("x", 16_384)}
          },
          %{"skip" => "Not a valid reason", "skip_evidence" => %{}}
        ]

    for skip <- invalid_skips do
      assert {:error, _reason, failed} =
               run(started_job(context), context.tenant, fn _ ->
                 page([account(), skip], "must-not-advance")
               end)

      assert failed.status == :failed
      assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
      assert {:ok, nil} = cursor(context)
    end
  end

  test "rolls back every record and checkpoint on an unresolved dependency within a page",
       context do
    job = started_job(context)
    bad = Map.put(transaction(), "bank_account_source_id", "missing-account")

    assert {:error, _reason, failed} =
             run(job, context.tenant, fn _ -> page([account(), bad], "lost-cursor") end)

    assert failed.status == :failed
    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(context)
  end

  test "rolls back balance observations together with a failed page and its checkpoint",
       context do
    assert {:ok, _} =
             run(started_job(context), context.tenant, fn _ -> page([account()], "before") end)

    [original] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    observed =
      update_in(account(), ["payload"], fn payload ->
        Map.merge(payload, %{
          "current_balance" => "250.10",
          "balance_as_of" => "2026-09-02T00:00:00Z"
        })
      end)

    missing_account = Map.put(transaction(), "bank_account_source_id", "missing")

    assert {:error, _, _} =
             run(started_job(context), context.tenant, fn _ ->
               page([observed, missing_account], "must-not-commit")
             end)

    assert Banking.get_bank_account!(original.id, tenant: context.tenant.id, authorize?: false) ==
             original

    assert {:ok, %{cursor_value: "before"}} = cursor(context)
  end

  @tag sandbox_isolation: "REPEATABLE READ"
  test "replay and balance refresh preserve authenticated posting, reconciliation and journals",
       context do
    create_default_chart(context.tenant.id)

    {user, tenant, tenant_user} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: context.tenant})

    actor = Actor.new(user, tenant, tenant_user)
    ConnectionDefaults.ensure_api_connection_id!(tenant)

    [bank_gl] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: "bank"]],
        tenant: tenant.id,
        authorize?: false
      )

    [expense_gl] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: "expense"]],
        tenant: tenant.id,
        authorize?: false
      )

    bank_record = put_in(account(), ["payload", "account_type"], "checking")
    transaction_record = put_in(transaction(), ["payload", "amount"], "-12.34")
    source_page = page([bank_record, transaction_record], "posted-cursor")
    assert {:ok, _} = run(started_job(context), tenant, fn _ -> source_page end)
    [bank] = Banking.list_bank_accounts!(tenant: tenant.id, authorize?: false)

    bank =
      Banking.update_bank_account!(bank, %{gl_account_id: bank_gl.id},
        tenant: tenant.id,
        actor: actor
      )

    [pending] = Banking.list_bank_transactions!(tenant: tenant.id, authorize?: false)

    command = [
      actor: actor,
      correlation_id: Ecto.UUID.generate(),
      executor_id: "native-contract-test",
      idempotency_key: Ecto.UUID.generate(),
      idempotency_scope: "native-contract-post",
      surface: :ui
    ]

    assert {:ok, posted} =
             BankTransactionMutationService.categorize_and_post(
               pending,
               %{transaction_type: "expense", expense_account_id: expense_gl.id},
               tenant,
               command
             )

    [policy_job] =
      all_enqueued(worker: RunPoliciesWorker)
      |> Enum.filter(&(&1.args["version_id"] == posted.version_id))

    assert Repo.with_tenant(tenant.id, fn ->
             Repo.get(CanonicalMutation, policy_job.args["mutation_id"])
           end)

    TenantContext.clear()
    assert :ok = perform_job(RunPoliciesWorker, policy_job.args)
    journals_before = Ledger.list_journal_entries!(tenant: tenant.id, authorize?: false)
    assert [_journal] = journals_before

    assert {:ok, reconciled} =
             BankTransactionSuccessorService.reconcile(
               posted.bank_transaction,
               tenant,
               Keyword.put(command, :idempotency_key, Ecto.UUID.generate())
             )

    assert reconciled.status == :reconciled
    assert is_binary(reconciled.metadata["bank_mutation_attempt_id"])
    assert is_binary(reconciled.metadata["bank_successor_attempt_id"])
    assert Decimal.equal?(reconciled.amount, Decimal.new(transaction_record["payload"]["amount"]))
    assert reconciled.currency == transaction_record["payload"]["currency"]

    assert {:ok, provider_posted_at} =
             Ecto.Type.cast(:utc_datetime_usec, transaction_record["payload"]["posted_at"])

    assert DateTime.compare(reconciled.posted_at, provider_posted_at) == :eq

    replay_record =
      put_in(transaction_record, ["payload", "metadata"], %{
        "bank_mutation_attempt_id" => "forged-attempt"
      })

    assert {:ok, replay_job} =
             run(started_job(context), tenant, fn _ ->
               page([bank_record, replay_record], "posted-cursor")
             end)

    [%{"outcomes" => duplicate_outcomes}] = replay_job.config_snapshot["nativePages"]

    assert [account_outcome, transaction_outcome] = duplicate_outcomes
    assert account_outcome["status"] == "duplicate"
    assert transaction_outcome["status"] == "duplicate"
    assert transaction_outcome["sourceMetadata"]["bank_mutation_attempt_id"] == "forged-attempt"

    replayed = Banking.get_bank_transaction!(reconciled.id, tenant: tenant.id, authorize?: false)
    assert replayed.status == :reconciled
    assert replayed.reconciled_at == reconciled.reconciled_at
    assert replayed.updated_at == reconciled.updated_at
    assert replayed.metadata == reconciled.metadata
    assert replayed.canonical_document_version_id == posted.version_id
    assert replayed.expense_account_id == expense_gl.id
    assert replayed.transaction_type == "expense"

    assert replayed.metadata["bank_mutation_attempt_id"] ==
             reconciled.metadata["bank_mutation_attempt_id"]

    assert replayed.metadata["bank_successor_attempt_id"] ==
             reconciled.metadata["bank_successor_attempt_id"]

    replayed_bank = Banking.get_bank_account!(bank.id, tenant: tenant.id, authorize?: false)
    assert replayed_bank.gl_account_id == bank_gl.id
    assert replayed_bank.updated_at == bank.updated_at

    balance_record =
      update_in(bank_record, ["payload"], fn payload ->
        Map.merge(payload, %{
          "current_balance" => "2500.10",
          "available_balance" => "2400.10",
          "balance_as_of" => "2026-09-02T12:00:00Z",
          "metadata" => %{"backfill" => %{"provenance" => %{"canonicalConnectionId" => "forged"}}}
        })
      end)

    assert {:ok, balance_job} =
             run(started_job(context), tenant, fn _ ->
               page([balance_record, transaction_record], "balance-cursor")
             end)

    assert [%{"outcomes" => [observation, duplicate]}] =
             balance_job.config_snapshot["nativePages"]

    assert observation["status"] == "ingested"
    assert duplicate["status"] == "duplicate"
    assert observation["sourceMetadata"] == balance_record["payload"]["metadata"]
    refreshed_bank = Banking.get_bank_account!(bank.id, tenant: tenant.id, authorize?: false)
    assert Decimal.equal?(refreshed_bank.current_balance, "2500.10")
    assert Decimal.equal?(refreshed_bank.available_balance, "2400.10")
    assert DateTime.compare(refreshed_bank.balance_as_of, ~U[2026-09-02 12:00:00Z]) == :eq
    assert refreshed_bank.updated_at == bank.updated_at
    assert refreshed_bank.metadata == bank.metadata
    assert refreshed_bank.gl_account_id == bank_gl.id

    for {field, value} <- [
          {"currency", "EUR"},
          {"account_type", "savings"}
        ] do
      changed_identity = put_in(balance_record, ["payload", field], value)

      assert {:error, _, _} =
               run(started_job(context), tenant, fn _ ->
                 page([changed_identity], "must-not-commit")
               end)
    end

    assert Banking.get_bank_account!(bank.id, tenant: tenant.id, authorize?: false) ==
             refreshed_bank

    renamed =
      update_in(balance_record, ["payload"], fn payload ->
        Map.merge(payload, %{"name" => "Renamed at the bank", "status" => "closed"})
      end)

    assert {:ok, _job} =
             run(started_job(context), tenant, fn _ -> page([renamed], "balance-cursor") end)

    assert Banking.get_bank_account!(bank.id, tenant: tenant.id, authorize?: false) ==
             refreshed_bank

    assert Ledger.list_journal_entries!(tenant: tenant.id, authorize?: false) == journals_before
    assert {:ok, checkpoint_before} = cursor(context)

    changed = put_in(transaction_record, ["payload", "amount"], "-99.00")

    assert {:error, _, _} =
             run(started_job(context), tenant, fn _ -> page([changed], "must-not-commit") end)

    assert Banking.get_bank_transaction!(reconciled.id, tenant: tenant.id, authorize?: false) ==
             replayed

    assert {:ok, checkpoint_after} = cursor(context)
    assert checkpoint_after.state == checkpoint_before.state
    assert Ledger.list_journal_entries!(tenant: tenant.id, authorize?: false) == journals_before

    assert {:ok, unreconciled} =
             BankTransactionSuccessorService.unreconcile(
               replayed,
               tenant,
               Keyword.put(command, :idempotency_key, Ecto.UUID.generate())
             )

    assert unreconciled.status == :posted

    # The same account observation remains compatible with another authenticated
    # reconciliation, as well as the subsequent unpost of the original posting.
    assert {:ok, reconciled_again} =
             BankTransactionSuccessorService.reconcile(
               unreconciled,
               tenant,
               Keyword.put(command, :idempotency_key, Ecto.UUID.generate())
             )

    assert {:ok, unreconciled} =
             BankTransactionSuccessorService.unreconcile(
               reconciled_again,
               tenant,
               Keyword.put(command, :idempotency_key, Ecto.UUID.generate())
             )

    assert {:ok, unposted} =
             BankTransactionMutationService.unpost(
               unreconciled,
               tenant,
               Keyword.put(command, :idempotency_key, Ecto.UUID.generate())
             )

    assert unposted.bank_transaction.status == :pending
    assert unposted.bank_transaction.canonical_document_version_id == nil
  end

  test "replay preserves host categorization on a pending transaction", context do
    create_default_chart(context.tenant.id)

    [expense_gl] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: "expense"]],
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, _} =
             run(started_job(context), context.tenant, fn _ ->
               page([account(), transaction()], "categorized-cursor")
             end)

    [pending] = Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)

    categorized =
      Banking.categorize_bank_transaction!(
        pending,
        %{
          expense_account_id: expense_gl.id,
          transaction_type: "expense",
          category: "Owner classification"
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    provider_update = put_in(transaction(), ["payload", "category"], "Provider classification")

    assert {:ok, _} =
             run(started_job(context), context.tenant, fn _ ->
               page([provider_update], "categorized-cursor")
             end)

    replayed =
      Banking.get_bank_transaction!(categorized.id,
        tenant: context.tenant.id,
        authorize?: false
      )

    assert replayed.status == :pending
    assert replayed.expense_account_id == expense_gl.id
    assert replayed.transaction_type == "expense"
    assert replayed.category == "Owner classification"
    assert replayed.canonical_document_version_id == nil
    assert Ledger.list_journal_entries!(tenant: context.tenant.id, authorize?: false) == []
  end

  test "retains committed pages and resumes from their checkpoint after a later page fails",
       context do
    job = started_job(context)

    assert {:error, _reason, _failed} =
             run(job, context.tenant, fn options ->
               case options[:params]["after"] do
                 nil ->
                   page([account()], "page-1", false)

                 "page-1" ->
                   page([Map.put(transaction(), "bank_account_source_id", "missing")], "page-2")
               end
             end)

    assert [original] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, %{cursor_value: "page-1"}} = cursor(context)

    retry = started_job(context)

    assert {:ok, completed} =
             run(retry, context.tenant, fn options ->
               assert options[:params]["after"] == "page-1"
               page([transaction()], "page-2")
             end)

    assert completed.items_imported == 1

    assert [record] =
             Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)

    assert record.bank_account_id == original.id
    assert {:ok, %{cursor_value: "page-2"}} = cursor(context)
  end

  test "rejects another connection's bank account and a direct UUID dependency", context do
    assert {:ok, _} =
             run(started_job(context), context.tenant, fn _ -> page([account()], "one") end)

    [bank_account] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    second = %{context | connection: connection(context.tenant)}

    assert {:error, _, _} =
             run(started_job(second), context.tenant, fn _ -> page([transaction()], "two") end)

    assert {:error, _, _} =
             run(started_job(second), context.tenant, fn _ -> page([account()], "two") end)

    assert Banking.get_bank_account!(bank_account.id,
             tenant: context.tenant.id,
             authorize?: false
           ).metadata["backfill"]["provenance"]["canonicalConnectionId"] == context.connection.id

    direct =
      transaction()
      |> Map.delete("bank_account_source_id")
      |> put_in(["payload", "bank_account_id"], bank_account.id)

    assert {:error, _, _} =
             run(started_job(second), context.tenant, fn _ -> page([direct], "two") end)

    assert [] = Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(second)
  end

  test "queued native imports use worker dispatch and wait for the connection concurrency slot",
       context do
    Platform.update_connection!(
      context.connection,
      %{config: %{"settings" => %{"scenario" => "worker_fixture"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    blocker = started_job(context)

    assert {:ok, queued, %Oban.Job{} = oban_job} =
             Imports.enqueue(
               context.tenant.id,
               context.connection.id,
               @stream,
               start: true
             )

    oban_job = Repo.get!(Oban.Job, oban_job.id)
    assert oban_job.args == %{"import_job_id" => queued.id, "tenant_id" => context.tenant.id}
    assert {:snooze, 60} = ImportWorker.perform(oban_job)

    assert %{status: :pending} =
             Import.get_import_job!(queued.id, tenant: context.tenant.id, authorize?: false)

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    Import.cancel_import_job!(blocker, tenant: context.tenant.id, authorize?: false)
    assert :ok = ImportWorker.perform(oban_job)

    assert %{status: :completed, items_imported: 1} =
             Import.get_import_job!(queued.id, tenant: context.tenant.id, authorize?: false)

    assert [%{source_id: "worker-account"}] =
             Banking.list_bank_accounts!(
               tenant: context.tenant.id,
               authorize?: false
             )

    assert {:ok, %{cursor_value: "worker-complete"}} = cursor(context)
  end

  test "worker throttling honors retry-after and terminates after the durable retry budget",
       context do
    Platform.update_connection!(
      context.connection,
      %{config: %{"settings" => %{"scenario" => "worker_throttled"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    assert {:ok, queued, %Oban.Job{} = oban_job} =
             Imports.enqueue(
               context.tenant.id,
               context.connection.id,
               @stream,
               start: true
             )

    oban_job = Repo.get!(Oban.Job, oban_job.id)

    assert {:snooze, 90} = ImportWorker.perform(oban_job)

    assert %{error_count: 1} =
             Import.get_import_job!(queued.id, tenant: context.tenant.id, authorize?: false)

    assert {:snooze, 300} = ImportWorker.perform(oban_job)

    assert %{error_count: 2} =
             Import.get_import_job!(queued.id, tenant: context.tenant.id, authorize?: false)

    assert {:cancel, _reason} = ImportWorker.perform(oban_job)

    assert %{status: :failed, error_count: 3} =
             Import.get_import_job!(queued.id, tenant: context.tenant.id, authorize?: false)

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert [] = Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(context)
  end

  test "cannot resolve a source reference from another tenant", context do
    assert {:ok, _} =
             run(started_job(context), context.tenant, fn _ -> page([account()], "one") end)

    other_tenant = tenant_fixture()
    other = %{tenant: other_tenant, connection: connection(other_tenant)}

    assert {:error, _, _} =
             run(started_job(other), other_tenant, fn _ -> page([transaction()], "two") end)

    assert [] = Banking.list_bank_transactions!(tenant: other_tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(other)
  end

  test "expired execution is recovered once without duplicating the imported record", context do
    Platform.update_connection!(
      context.connection,
      %{config: %{"settings" => %{"scenario" => "worker_fixture"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    job = started_job(context)

    ExecutionLease.recover_expired(context.tenant.id)
    refute Enum.any?(all_enqueued(worker: ImportWorker), &Map.has_key?(&1.args, "recovery_for"))

    assert {:snooze, 60} =
             ImportWorker.perform(%Oban.Job{
               args: %{
                 "tenant_id" => context.tenant.id,
                 "import_job_id" => job.id
               }
             })

    Repo.with_tenant(context.tenant.id, fn ->
      job
      |> Ecto.Changeset.change(
        execution_expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
      )
      |> Repo.update!()
    end)

    ExecutionLease.recover_expired(context.tenant.id)
    ExecutionLease.recover_expired(context.tenant.id)

    [recovery] =
      all_enqueued(worker: ImportWorker)
      |> Enum.filter(&(&1.args["recovery_for"] == job.execution_token))

    assert :ok = ImportWorker.perform(recovery)
    completed = Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)
    assert completed.status == :completed
    refute completed.execution_token == job.execution_token
    assert completed.items_imported == 1
    assert {:ok, %{cursor_value: "worker-complete"}} = cursor(context)

    assert [%{source_id: "worker-account"}] =
             Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    assert {:cancel, :completed} = ImportWorker.perform(recovery)
  end

  test "queued recovery honors pause and cannot replace a later explicit resume", context do
    Platform.update_connection!(
      context.connection,
      %{config: %{"settings" => %{"scenario" => "worker_fixture"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    job = started_job(context)
    recovery = expired_recovery(job)

    paused = Import.pause_import_job!(job, tenant: context.tenant.id, authorize?: false)
    assert {:cancel, :paused} = ImportWorker.perform(recovery)

    assert {:error, :paused} =
             ConnectorSyncConcurrencyPolicy.start_import_job(job,
               recovery_for: job.execution_token,
               recovery_job_id: recovery.id
             )

    assert Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false).status ==
             :paused

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    Import.resume_import_job!(paused, tenant: context.tenant.id, authorize?: false)
    assert {:cancel, :stale_import_recovery} = ImportWorker.perform(recovery)

    assert Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false).status ==
             :pending

    assert :ok =
             ImportWorker.perform(%Oban.Job{
               args: %{
                 "tenant_id" => context.tenant.id,
                 "import_job_id" => job.id
               }
             })
  end

  test "recovery cannot claim a different generation even after that newer lease expires",
       context do
    job = started_job(context)
    recovery = expired_recovery(job)
    assert {:ok, replacement} = ConnectorSyncConcurrencyPolicy.start_import_job(job)

    Repo.with_tenant(context.tenant.id, fn ->
      replacement
      |> Ecto.Changeset.change(
        execution_expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
      )
      |> Repo.update!()
    end)

    assert {:cancel, :stale_import_recovery} = ImportWorker.perform(recovery)

    assert {:error, :stale_import_recovery} =
             ConnectorSyncConcurrencyPolicy.start_import_job(job,
               recovery_for: job.execution_token,
               recovery_job_id: recovery.id
             )

    current = Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)
    assert current.execution_token == replacement.execution_token
    assert current.status == :running
    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    Import.cancel_import_job!(current, tenant: context.tenant.id, authorize?: false)
    assert {:cancel, :cancelled} = ImportWorker.perform(recovery)
  end

  test "recovery retains configured retry budget and follows its own failed execution", context do
    Platform.update_connection!(
      context.connection,
      %{config: %{"settings" => %{"scenario" => "worker_throttled"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    job = started_job(context)

    job =
      Repo.with_tenant(context.tenant.id, fn ->
        job |> Ecto.Changeset.change(max_retries: 5) |> Repo.update!()
      end)

    recovery = expired_recovery(job)
    assert recovery.max_attempts == 5

    for error_count <- 1..4 do
      retry = Repo.get!(Oban.Job, recovery.id)
      assert {:snooze, _delay} = ImportWorker.perform(retry)
      current = Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)
      queued = Repo.get!(Oban.Job, recovery.id)
      assert current.status == :failed
      assert current.error_count == error_count
      assert queued.args["recovery_for"] == current.execution_token
      assert queued.args["recovery_claimed"] == true
    end

    assert {:cancel, _reason} = ImportWorker.perform(Repo.get!(Oban.Job, recovery.id))

    assert Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false).error_count ==
             5

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
  end

  test "reclaimed execution resumes the existing import at its last committed page", context do
    job = started_job(context)

    assert {:error, _} =
             run(job, context.tenant, fn options ->
               case options[:params]["after"] do
                 nil ->
                   page([account()], "committed-page", false)

                 "committed-page" ->
                   Repo.with_tenant(context.tenant.id, fn ->
                     current =
                       Import.get_import_job!(job.id,
                         tenant: context.tenant.id,
                         authorize?: false
                       )

                     current
                     |> Ecto.Changeset.change(
                       execution_expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
                     )
                     |> Repo.update!()
                   end)

                   page([transaction()], "uncommitted-page")
               end
             end)

    assert {:ok, %{cursor_value: "committed-page"}} = cursor(context)
    assert [] = Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, recovered} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
    assert recovered.items_imported == 1

    assert {:ok, completed} =
             run(recovered, context.tenant, fn options ->
               assert options[:params]["after"] == "committed-page"
               page([transaction()], "recovered-page")
             end)

    assert completed.id == job.id
    assert completed.items_imported == 2
    assert [_account] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    assert [_transaction] =
             Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)

    assert {:ok, %{cursor_value: "recovered-page"}} = cursor(context)
  end

  test "legacy running rows without an execution token recover after the grace period", context do
    Platform.update_connection!(
      context.connection,
      %{config: %{"settings" => %{"scenario" => "worker_fixture"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    job = started_job(context)

    Repo.with_tenant(context.tenant.id, fn ->
      job
      |> Ecto.Changeset.change(
        execution_token: nil,
        execution_expires_at: nil,
        started_at: DateTime.add(DateTime.utc_now(), -360, :second)
      )
      |> Repo.update!()
    end)

    ExecutionLease.recover_expired(context.tenant.id)

    [recovery] =
      all_enqueued(worker: ImportWorker)
      |> Enum.filter(&(&1.args["recovery_for"] == "legacy"))

    assert :ok = ImportWorker.perform(recovery)

    assert %{status: :completed, execution_token: token} =
             Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)

    assert is_binary(token)
  end

  test "a stale callback cannot commit or fail a reclaimed import attempt", context do
    job = started_job(context)
    test_process = self()

    assert {:error, _reason} =
             run(job, context.tenant, fn _ ->
               Repo.with_tenant(context.tenant.id, fn ->
                 current =
                   Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)

                 current
                 |> Ecto.Changeset.change(
                   execution_expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
                 )
                 |> Repo.update!()
               end)

               assert {:ok, replacement} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
               send(test_process, {:replacement_execution, replacement.execution_token})
               page([account()], "stale-page")
             end)

    assert_received {:replacement_execution, replacement_token}
    current = Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)
    assert current.status == :running
    assert current.execution_token == replacement_token
    refute current.execution_token == job.execution_token
    assert current.error_count == 0
    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(context)
  end

  test "expired callbacks are fenced even before another worker reclaims the lease", context do
    job = started_job(context)

    assert {:error, _reason} =
             run(job, context.tenant, fn _ ->
               Repo.with_tenant(context.tenant.id, fn ->
                 current =
                   Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)

                 current
                 |> Ecto.Changeset.change(
                   execution_expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
                 )
                 |> Repo.update!()
               end)

               page([account()], "expired-page")
             end)

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(context)

    assert %{status: :running, error_count: 0} =
             Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)
  end

  test "cancellation during fetch fences the page and preserves cancelled job state", context do
    job = started_job(context)

    assert {:error, _reason} =
             run(job, context.tenant, fn _ ->
               Import.cancel_import_job!(job, tenant: context.tenant.id, authorize?: false)
               page([account()], "cancelled-page")
             end)

    assert %{status: :cancelled} =
             Import.get_import_job!(job.id, tenant: context.tenant.id, authorize?: false)

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(context)
  end

  test "rejects changed connection settings and a different package identity before fetching",
       context do
    test_process = self()

    unexpected_fetch = fn _ ->
      send(test_process, :unexpected_provider_fetch)
      %{}
    end

    job = started_job(context)

    Platform.update_connection!(
      context.connection,
      %{sync_settings: %{@stream => %{"enabled" => false}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    assert {:error, _, _} =
             run(job, context.tenant, unexpected_fetch)

    Platform.update_connection!(context.connection, %{sync_settings: %{}},
      tenant: context.tenant.id,
      authorize?: false
    )

    job = started_job(context)

    Application.put_env(:backfill_core, Registry, [
      {BankConnector,
       package_digest: String.duplicate("b", 64), source_revision: "different-revision"}
    ])

    assert {:error, _, _} = run(job, context.tenant, unexpected_fetch)
    refute_received :unexpected_provider_fetch
    assert {:ok, nil} = cursor(context)
  end

  test "rejects floating-point monetary fields before committing any page outcomes", context do
    for {record, field} <- [
          {account(), "current_balance"},
          {account(), "available_balance"},
          {transaction(), "amount"},
          {transaction(), "running_balance"}
        ] do
      record = Map.put(record, "float_field", field)

      records =
        if record["document_type"] == "bank_transaction", do: [account(), record], else: [record]

      assert {:error, _, _} =
               run(started_job(context), context.tenant, fn _ -> page(records, "invalid") end)
    end

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert [] = Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(context)
  end

  test "rejects non-JSON callback checkpoints without persisting converted cursor values",
       context do
    for kind <- ["atom_keys", "date_struct", "tuple"] do
      assert {:error, _, _} =
               run(started_job(context), context.tenant, fn _ ->
                 %{"checkpoint_kind" => kind, "records" => [account()]}
               end)
    end

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(context)
  end

  test "an empty terminal page must preserve the existing cursor rather than reset it", context do
    assert {:ok, _} =
             run(started_job(context), context.tenant, fn _ ->
               page([account()], "durable-cursor")
             end)

    assert {:ok, before} = cursor(context)

    assert {:error, _, _} =
             run(started_job(context), context.tenant, fn options ->
               assert options[:params]["after"] == "durable-cursor"
               page([], nil)
             end)

    assert {:ok, after_failure} = cursor(context)
    assert after_failure.state == before.state
    assert after_failure.last_synced_at == before.last_synced_at

    assert {:ok, _} =
             run(started_job(context), context.tenant, fn _ -> page([], "durable-cursor") end)

    assert {:ok, %{cursor_value: "durable-cursor"}} = cursor(context)
  end

  test "fences persisted cursor versions and canonical connection identity before fetching",
       context do
    assert {:ok, _} =
             run(started_job(context), context.tenant, fn _ ->
               page([account()], "durable-cursor")
             end)

    assert {:ok, before} = cursor(context)
    test_process = self()

    for {field, value} <- [
          {"nativeCursorVersion", 2},
          {"canonicalConnectionId", Ecto.UUID.generate()}
        ] do
      mismatched =
        Import.update_sync_cursor!(before, %{state: Map.put(before.state, field, value)},
          tenant: context.tenant.id,
          authorize?: false
        )

      assert {:error, _, _} =
               run(started_job(context), context.tenant, fn _ ->
                 send(test_process, :incompatible_cursor_fetched)
                 page([], "unexpected")
               end)

      refute_received :incompatible_cursor_fetched
      assert {:ok, after_failure} = cursor(context)
      assert after_failure.state == mismatched.state
      assert after_failure.cursor_value == "durable-cursor"
    end
  end

  test "setup returns host-owned success and validates option results", context do
    assert {:ok, %{"status" => "connected"}} =
             Imports.test_connection(context.tenant.id, context.connection.id)

    assert {:ok, [%{id: "credit-1", label: "Credit account"}]} =
             Imports.discover_options(
               context.tenant.id,
               context.connection.id,
               "account_id",
               %{"search" => "credit"}
             )

    assert {:error, _} =
             Imports.discover_options(
               context.tenant.id,
               context.connection.id,
               "unknown_setting",
               %{}
             )

    Platform.update_connection!(
      context.connection,
      %{config: %{"settings" => %{"scenario" => "setup_extra"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    assert {:ok, [%{id: "credit-1", label: "Credit account"}]} =
             Imports.discover_options(
               context.tenant.id,
               context.connection.id,
               "account_id",
               %{}
             )

    Platform.update_connection!(
      context.connection,
      %{config: %{"settings" => %{"scenario" => "setup_oversized"}}},
      tenant: context.tenant.id,
      authorize?: false
    )

    assert {:error, _} =
             Imports.discover_options(
               context.tenant.id,
               context.connection.id,
               "account_id",
               %{}
             )
  end

  test "web actors need connector write permission for imports and setup", context do
    member = Actor.new(nil, context.tenant, %{role: :member, tenant_id: context.tenant.id})
    admin = Actor.new(nil, context.tenant, %{role: :admin, tenant_id: context.tenant.id})

    assert {:error, _} =
             Imports.enqueue(context.tenant.id, context.connection.id, @stream,
               start: false,
               actor: member
             )

    assert {:error, _} =
             Imports.test_connection(context.tenant.id, context.connection.id, actor: member)

    assert {:error, _} =
             Imports.discover_options(
               context.tenant.id,
               context.connection.id,
               "account_id",
               %{},
               actor: member
             )

    assert {:ok, _job, nil} =
             Imports.enqueue(context.tenant.id, context.connection.id, @stream,
               start: false,
               actor: admin
             )

    assert {:ok, %{"status" => "connected"}} =
             Imports.test_connection(
               context.tenant.id,
               context.connection.id,
               actor: admin
             )

    other_tenant = tenant_fixture()
    other_admin = Actor.new(nil, other_tenant, %{role: :admin, tenant_id: other_tenant.id})

    assert {:error, _} =
             Imports.enqueue(context.tenant.id, context.connection.id, @stream,
               start: false,
               actor: other_admin
             )
  end

  test "setup callback errors and invalid result shapes expose no credential-bearing diagnostics",
       context do
    for scenario <- ["setup_error", "setup_invalid"] do
      Platform.update_connection!(
        context.connection,
        %{config: %{"settings" => %{"scenario" => scenario}}},
        tenant: context.tenant.id,
        authorize?: false
      )

      assert {:error, test_error} =
               Imports.test_connection(context.tenant.id, context.connection.id)

      assert {:error, options_error} =
               Imports.discover_options(
                 context.tenant.id,
                 context.connection.id,
                 "account_id",
                 %{}
               )

      refute inspect({test_error, options_error}) =~ "secret-token-do-not-persist"
    end
  end

  test "unsupported GL records and connector-controlled accounting fields cannot persist",
       context do
    records = [
      Map.put(account(), "document_type", "expense"),
      put_in(account(), ["payload", "gl_account_id"], Ecto.UUID.generate()),
      put_in(transaction(), ["payload", "status"], "posted"),
      put_in(transaction(), ["payload", "expense_account_code"], "6000")
    ]

    for record <- records do
      assert {:error, _, _} =
               run(started_job(context), context.tenant, fn _ -> page([record], "invalid") end)
    end

    assert [] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert {:ok, nil} = cursor(context)
  end

  test "malformed callbacks and secret-bearing errors persist only sanitized failures", context do
    bodies = [
      %{"malformed_callback" => true},
      page([%{"malformed_normalization" => true}], "invalid"),
      page([], nil, false),
      %{"callback_error" => "secret-token-do-not-persist"}
    ]

    for body <- bodies do
      assert {:error, reason, failed} =
               run(started_job(context), context.tenant, fn _ -> body end)

      refute inspect({reason, failed.last_error, failed.error_details, failed.config_snapshot}) =~
               "secret-token-do-not-persist"
    end

    assert {:ok, nil} = cursor(context)
  end

  defp connection(tenant) do
    Platform.create_connection!(
      %{
        connector: BankConnector.descriptor().key,
        connection_id: "native-#{System.unique_integer([:positive])}",
        label: "Native boundary test"
      },
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp expired_recovery(job) do
    Repo.with_tenant(job.tenant_id, fn ->
      job
      |> Ecto.Changeset.change(
        execution_expires_at: DateTime.add(DateTime.utc_now(), -1, :second)
      )
      |> Repo.update!()
    end)

    ExecutionLease.recover_expired(job.tenant_id)

    all_enqueued(worker: ImportWorker)
    |> Enum.find(
      &(&1.args["import_job_id"] == job.id and &1.args["recovery_for"] == job.execution_token)
    )
  end

  defp started_job(context) do
    assert {:ok, job, nil} =
             Imports.enqueue(context.tenant.id, context.connection.id, @stream, start: false)

    assert {:ok, job} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
    job
  end

  defp run(job, tenant, response) do
    Imports.run_import(job, tenant,
      http: [
        transport: fn options ->
          {:ok, %{status: 200, headers: %{}, body: response.(options)}}
        end
      ]
    )
  end

  defp cursor(context) do
    case Import.get_sync_cursor(
           context.connection.connector,
           context.connection.connection_id,
           @stream,
           tenant: context.tenant.id,
           authorize?: false
         ) do
      {:ok, cursors} -> {:ok, List.first(cursors)}
      error -> error
    end
  end

  defp page(records, checkpoint, done \\ true),
    do: %{"records" => records, "next" => checkpoint, "done" => done}

  defp account do
    %{
      "document_type" => "bank_account",
      "source_id" => "credit-1",
      "payload" => %{
        "institution_name" => "Fixture Bank",
        "name" => "Credit account",
        "account_type" => "credit_card",
        "currency" => "USD"
      }
    }
  end

  defp transaction do
    %{
      "document_type" => "bank_transaction",
      "source_id" => "transaction-1",
      "bank_account_source_id" => "credit-1",
      "payload" => %{
        "amount" => "12.34",
        "currency" => "USD",
        "posted_at" => "2026-09-01T00:00:00Z",
        "description" => "Fixture purchase",
        "transaction_type" => "credit_card_charge"
      }
    }
  end
end
