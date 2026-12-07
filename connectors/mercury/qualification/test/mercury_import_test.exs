# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillMercury.ImportTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.TenantsFixtures

  alias Ash.Resource.Info
  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Connectors.{Imports, Registry}
  alias Backfill.Domains.{Banking, Import, Ledger, Platform}
  alias Backfill.Finance.{BankTransactionMutationService, BankTransactionSuccessorService}

  alias Backfill.Platform.{
    ConnectionDefaults,
    ConnectorSyncConcurrencyPolicy,
    HttpAllowlist,
    TenantHttpBudget
  }

  alias Backfill.Secrets
  alias Backfill.Workers.RunPoliciesWorker
  alias BackfillMercury.Connector

  setup do
    previous_http = Application.get_env(:backfill_core, HttpAllowlist, [])

    assert [{Connector, identity}] = Application.fetch_env!(:backfill_core, Registry)
    assert byte_size(identity[:package_digest]) == 64

    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn _ -> [{93, 184, 216, 34}] end
    )

    on_exit(fn ->
      Application.put_env(:backfill_core, HttpAllowlist, previous_http)
    end)

    TenantHttpBudget.reset()
    tenant = tenant_fixture()

    connection =
      Platform.create_connection!(
        %{
          connector: "mercury",
          connection_id: "primary",
          label: "Mercury IO",
          secret_ref: Ecto.UUID.generate(),
          config: %{"settings" => %{"account_ids" => "credit-1"}},
          sync_settings: %{"credit_accounts" => %{"enabled" => true}}
        },
        tenant: tenant.id,
        authorize?: false
      )

    {:ok, _secret} =
      Secrets.create_secret(%{
        tenant_id: tenant.id,
        connector: "mercury",
        ref: connection.secret_ref,
        name: "api_token",
        encrypted_value: "synthetic-mercury-token"
      })

    %{tenant: tenant, connection: connection, package_digest: identity[:package_digest]}
  end

  test "imports raw decimal JSON exactly and resumes overlapping provider pages", context do
    raw =
      ~s({"transactions":[{"id":"txn-1","accountId":"credit-1","kind":"creditCardTransaction","status":"sent","amount":-9007199254740993.17,"currency":"USD","postedAt":"2026-09-01T00:00:00Z"}],"hasMore":true,"page":{"nextPage":"opaque-next"}})

    assert {:ok, job} =
             run(context, [credit()], fn params ->
               refute Map.has_key?(params, "accountId")
               assert params["order"] == "asc"
               assert params["limit"] == 999

               case params["start_after"] do
                 nil -> raw
                 "opaque-next" -> page([transaction("txn-2", %{"amount" => "-0.01"})])
               end
             end)

    assert job.status == :completed
    accounts = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)
    assert [account] = accounts
    assert account.source_system == "mercury"

    assert account.metadata["backfill"]["provenance"]["nativeImplementation"]["package_digest"] ==
             context.package_digest

    rows = Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)
    assert length(rows) == 2
    first = Enum.find(rows, &(&1.source_id == "txn-1"))
    assert Decimal.equal?(first.amount, "-9007199254740993.17")
    assert first.bank_account_id == account.id
    cursor_before = cursor(context)

    assert {:ok, _} =
             run(context, [credit()], fn params ->
               assert params["start_after"] == "txn-2"
               page([transaction("txn-2", %{"amount" => "-0.01"})])
             end)

    assert Enum.map(
             Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false),
             & &1.id
           ) ==
             [account.id]

    replayed = Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)
    assert Enum.sort(Enum.map(replayed, & &1.id)) == Enum.sort(Enum.map(rows, & &1.id))
    assert cursor(context).id == cursor_before.id

    assert {:ok, _} = run(context, [credit()], fn _ -> page([]) end)
    assert checkpoints(cursor(context)) == [%{"cursorValue" => "txn-2"}]

    assert stored(
             Platform.get_connection!(context.connection.id,
               tenant: context.tenant.id,
               authorize?: false
             )
           ) ==
             stored(context.connection)
  end

  test "refreshes native Mercury records without overwriting host categorization", context do
    create_default_chart(context.tenant.id)

    [expense] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: "expense"]],
        tenant: context.tenant.id,
        authorize?: false
      )

    metadata = %{
      "mercury" => %{"note" => "Retain this note"},
      "backfill" => %{
        "note" => "Host metadata",
        "provenance" => %{
          "source" => "native_connector",
          "canonicalConnectionId" => context.connection.id
        }
      }
    }

    account =
      Banking.ingest_bank_account!(
        %{
          tenant_id: context.tenant.id,
          canonical: %{
            "source_system" => "mercury",
            "source_id" => "credit-1",
            "connection_id" => context.connection.id,
            "institution_name" => "Mercury",
            "name" => "Mercury IO",
            "account_type" => "credit_card",
            "currency" => "USD",
            "current_balance" => "100.00",
            "available_balance" => "900.00",
            "status" => "active",
            "balance_as_of" => "2026-01-01T00:00:00Z",
            "metadata" => metadata
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    existing =
      Banking.ingest_bank_transaction!(
        %{
          tenant_id: context.tenant.id,
          bank_account_id: account.id,
          canonical: %{
            "source_system" => "mercury",
            "source_id" => "txn-1",
            "connection_id" => context.connection.id,
            "bank_account_id" => account.id,
            "amount" => "-12.34",
            "currency" => "USD",
            "posted_at" => "2026-09-01T00:00:00Z",
            "transaction_type" => "credit_card_charge",
            "description" => "Synthetic purchase",
            "metadata" => metadata
          }
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    existing =
      Banking.categorize_bank_transaction!(
        existing,
        %{
          expense_account_id: expense.id,
          transaction_type: "expense",
          category: "Owner category"
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:ok, _} = run(context, [credit()], fn _ -> page([transaction("txn-1")]) end)

    assert [refreshed_account] =
             Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    assert [refreshed] =
             Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)

    assert refreshed_account.id == account.id
    assert refreshed.id == existing.id
    assert refreshed.source_id == "txn-1"
    assert refreshed.expense_account_id == expense.id
    assert refreshed.category == "Owner category"
    assert refreshed.transaction_type == "expense"
    assert refreshed.metadata["mercury"] == %{"note" => "Retain this note"}
    assert refreshed.metadata["backfill"]["note"] == "Host metadata"

    assert refreshed.metadata["backfill"]["provenance"]["canonicalConnectionId"] ==
             context.connection.id

    assert Ledger.list_journal_entries!(tenant: context.tenant.id, authorize?: false) == []
  end

  test "records skipped provider identities before advancing past them", context do
    assert {:ok, job} =
             run(context, [credit()], fn _ ->
               page([
                 transaction("imported"),
                 transaction("cancelled", %{"status" => "cancelled"}),
                 transaction("not-credit", %{
                   "kind" => "ach",
                   "accountId" => "checking-1",
                   "details" => %{}
                 })
               ])
             end)

    assert [row] = Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)
    assert row.source_id == "imported"
    assert checkpoints(cursor(context)) == [%{"cursorValue" => "not-credit"}]
    assert [%{"outcomes" => [_, _, cancelled, not_credit]}] = job.config_snapshot["nativePages"]

    assert cancelled == %{
             "status" => "skipped",
             "reason" => "mercury_status_cancelled",
             "sourceEvidence" => %{
               "sourceId" => "cancelled",
               "documentType" => "bank_transaction"
             }
           }

    assert not_credit["sourceEvidence"]["sourceId"] == "not-credit"
    assert not_credit["reason"] == "not_mercury_credit_transaction"
  end

  test "does not adopt an unmigrated legacy cursor or advance it", context do
    old_state = %{
      "canonicalConnectionId" => context.connection.id,
      "checkpoint" => %{"cursorValue" => "old-cursor"}
    }

    old =
      Import.create_sync_cursor!(
        %{
          connector: "mercury",
          connection_id: "primary",
          stream: "bank_transactions",
          cursor_value: "old-cursor",
          state: old_state
        },
        tenant: context.tenant.id,
        authorize?: false
      )

    assert {:error, _, _} =
             run(context, [credit()], fn _ ->
               flunk("unmigrated cursor reached transaction fetch")
             end)

    assert stored(cursor(context)) == stored(old)
    assert Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false) == []
    assert Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false) == []
  end

  test "committed page survives a later failure and the failed page's balances roll back",
       context do
    assert {:error, _, _} =
             run(context, [credit()], fn params ->
               case params["start_after"] do
                 nil -> page([transaction("txn-1")], true, "page-1")
                 "page-1" -> {:error, %Req.TransportError{reason: :timeout}}
               end
             end)

    assert [record] =
             Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)

    assert record.source_id == "txn-1"
    before = cursor(context)
    assert checkpoints(before) == [%{"cursorValue" => "page-1"}]
    [bank_before] = Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

    assert {:error, _, _} =
             run(context, [credit(%{"currentBalance" => "500.00"})], fn params ->
               assert params["start_after"] == "page-1"

               page(
                 [transaction("txn-2", %{"amount" => "not-a-number"})],
                 false,
                 "must-not-commit"
               )
             end)

    assert cursor(context).state == before.state

    assert stored(
             Banking.get_bank_account!(bank_before.id,
               tenant: context.tenant.id,
               authorize?: false
             )
           ) == stored(bank_before)

    assert {:ok, _} =
             run(context, [credit(%{"currentBalance" => "500.00"})], fn params ->
               assert params["start_after"] == "page-1"
               page([transaction("txn-1"), transaction("txn-2")])
             end)

    assert length(Banking.list_bank_transactions!(tenant: context.tenant.id, authorize?: false)) ==
             2

    assert cursor(context).id == before.id
    assert checkpoints(cursor(context)) == [%{"cursorValue" => "txn-2"}]
  end

  test "account/card/date selections have independent persisted cursors", context do
    settings = %{
      "account_ids" => "credit-1",
      "card_ids" => "card-1",
      "import_start_date" => "2026-01-01"
    }

    context = put_settings(context, settings)

    for {date, expected} <- [
          {"2026-01-01", nil},
          {"2026-02-01", nil},
          {"2026-01-01", "txn-2026-01-01"}
        ] do
      context = put_settings(context, Map.put(settings, "import_start_date", date))

      assert {:ok, _} =
               run(context, [credit()], fn params ->
                 assert params["postedStart"] == date
                 assert params["cardId"] == ["card-1"]
                 assert params["start_after"] == expected
                 page([transaction("txn-#{date}")])
               end)
    end

    state = cursor(context).state
    assert map_size(state["partitions"]) == 2

    assert Enum.sort(checkpoints(cursor(context))) ==
             [%{"cursorValue" => "txn-2026-01-01"}, %{"cursorValue" => "txn-2026-02-01"}]
  end

  @tag sandbox_isolation: "REPEATABLE READ"
  test "Mercury balance refresh after posting preserves reconciliation, journals and later unposting",
       context do
    create_default_chart(context.tenant.id)

    {user, tenant, tenant_user} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: context.tenant})

    actor = Actor.new(user, tenant, tenant_user)
    ConnectionDefaults.ensure_api_connection_id!(tenant)

    assert {:ok, _} = run(context, [credit()], fn _ -> page([transaction("txn-1")]) end)
    [bank] = Banking.list_bank_accounts!(tenant: tenant.id, authorize?: false)
    [pending] = Banking.list_bank_transactions!(tenant: tenant.id, authorize?: false)

    [liability] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: "credit_card"]],
        tenant: tenant.id,
        authorize?: false
      )

    [expense] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: "expense"]],
        tenant: tenant.id,
        authorize?: false
      )

    bank =
      Banking.update_bank_account!(bank, %{gl_account_id: liability.id},
        tenant: tenant.id,
        actor: actor
      )

    command = [
      actor: actor,
      correlation_id: Ecto.UUID.generate(),
      executor_id: "mercury-qualification",
      idempotency_key: Ecto.UUID.generate(),
      idempotency_scope: "mercury-post",
      surface: :ui
    ]

    assert {:ok, posted} =
             BankTransactionMutationService.categorize_and_post(
               pending,
               %{transaction_type: "credit_card_charge", expense_account_id: expense.id},
               tenant,
               command
             )

    [policy_job] =
      all_enqueued(worker: RunPoliciesWorker)
      |> Enum.filter(&(&1.args["version_id"] == posted.version_id))

    assert :ok = perform_job(RunPoliciesWorker, policy_job.args)
    journals = Ledger.list_journal_entries!(tenant: tenant.id, authorize?: false)
    assert [_] = journals

    assert {:ok, reconciled} =
             BankTransactionSuccessorService.reconcile(
               posted.bank_transaction,
               tenant,
               Keyword.put(command, :idempotency_key, Ecto.UUID.generate())
             )

    assert {:ok, _} =
             run(
               context,
               [credit(%{"currentBalance" => "150.01", "availableBalance" => "849.99"})],
               fn _ ->
                 page([transaction("txn-1"), transaction("txn-2")])
               end
             )

    refreshed_bank = Banking.get_bank_account!(bank.id, tenant: tenant.id, authorize?: false)
    assert Decimal.equal?(refreshed_bank.current_balance, "150.01")
    assert refreshed_bank.updated_at == bank.updated_at
    assert DateTime.compare(refreshed_bank.balance_as_of, bank.balance_as_of) == :gt

    assert stored(
             Banking.get_bank_transaction!(reconciled.id, tenant: tenant.id, authorize?: false)
           ) == stored(reconciled)

    assert Ledger.list_journal_entries!(tenant: tenant.id, authorize?: false) == journals
    assert length(Banking.list_bank_transactions!(tenant: tenant.id, authorize?: false)) == 2

    assert {:ok, unreconciled} =
             BankTransactionSuccessorService.unreconcile(
               reconciled,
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

  defp run(context, accounts, transactions) do
    assert {:ok, job, nil} =
             Imports.enqueue(context.tenant.id, context.connection.id, "bank_transactions",
               start: false
             )

    assert {:ok, job} = ConnectorSyncConcurrencyPolicy.start_import_job(job)

    Imports.run_import(job, context.tenant,
      http: [
        transport: fn options ->
          assert Map.new(options[:headers])["authorization"] == "Bearer synthetic-mercury-token"
          assert options[:connect_options][:hostname] == "api.mercury.com"

          body =
            case URI.parse(options[:url]).path do
              "/api/v1/credit" ->
                %{"accounts" => accounts}

              "/api/v1/transactions" ->
                params =
                  if is_list(options[:params]) do
                    options[:params]
                    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
                    |> Map.new(fn
                      {"cardId", values} -> {"cardId", values}
                      {key, [value]} -> {key, value}
                    end)
                  else
                    options[:params]
                  end

                transactions.(params)
            end

          case body do
            {:error, _} = error ->
              error

            value ->
              {:ok,
               %{
                 status: 200,
                 headers: %{},
                 body: if(is_binary(value), do: value, else: Jason.encode!(value))
               }}
          end
        end
      ]
    )
  end

  defp cursor(context) do
    context.tenant.id
    |> then(
      &Import.get_sync_cursor!("mercury", "primary", "bank_transactions",
        tenant: &1,
        authorize?: false
      )
    )
    |> List.first()
  end

  defp stored(record),
    do: Map.take(record, Enum.map(Info.attributes(record.__struct__), & &1.name))

  defp checkpoints(cursor),
    do: cursor.state["partitions"] |> Map.values() |> Enum.map(& &1["checkpoint"])

  defp put_settings(context, settings) do
    connection =
      Platform.update_connection!(context.connection, %{config: %{"settings" => settings}},
        tenant: context.tenant.id,
        authorize?: false
      )

    %{context | connection: connection}
  end

  defp credit(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => "credit-1",
        "name" => "Mercury IO",
        "status" => "active",
        "currency" => "USD",
        "currentBalance" => "100.00",
        "availableBalance" => "900.00",
        "cards" => [%{"id" => "card-1"}]
      },
      overrides
    )
  end

  defp transaction(id, overrides \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "accountId" => "credit-1",
        "kind" => "creditCardTransaction",
        "status" => "sent",
        "amount" => "-12.34",
        "currency" => "USD",
        "postedAt" => "2026-09-01T00:00:00Z",
        "bankDescription" => "Synthetic purchase",
        "details" => %{"creditCardInfo" => %{"id" => "card-1"}}
      },
      overrides
    )
  end

  defp page(records, more \\ false, next \\ nil),
    do: %{"transactions" => records, "hasMore" => more, "page" => %{"nextPage" => next}}
end
