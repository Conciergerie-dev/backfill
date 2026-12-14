# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillQonto.ImportTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Backfill.TenantsFixtures

  alias Backfill.AccountsFixtures
  alias Backfill.Actor
  alias Backfill.Connectors.{Imports, Registry}
  alias Backfill.Domains.{Banking, Import, Ledger, Platform}
  alias Backfill.Finance.BankTransactionMutationService

  alias Backfill.Platform.{
    ConnectionDefaults,
    ConnectorSyncConcurrencyPolicy,
    HttpAllowlist,
    TenantHttpBudget
  }

  alias Backfill.Secrets
  alias Backfill.Workers.RunPoliciesWorker
  alias BackfillQonto.Connector

  @token "ma-societe-1234:synthetic-qonto-key"

  setup do
    previous_http = Application.get_env(:backfill_core, HttpAllowlist, [])
    assert [{Connector, _identity}] = Application.fetch_env!(:backfill_core, Registry)

    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn _ -> [{93, 184, 216, 34}] end
    )

    on_exit(fn -> Application.put_env(:backfill_core, HttpAllowlist, previous_http) end)
    TenantHttpBudget.reset()
    tenant = tenant_fixture(%{country: "FR", functional_currency: "EUR"})

    connection =
      Platform.create_connection!(
        %{
          connector: "qonto",
          connection_id: "primary",
          label: "Qonto",
          secret_ref: Ecto.UUID.generate(),
          config: %{"settings" => %{}},
          sync_settings: %{}
        },
        tenant: tenant.id,
        authorize?: false
      )

    {:ok, _secret} =
      Secrets.create_secret(%{
        tenant_id: tenant.id,
        connector: "qonto",
        ref: connection.secret_ref,
        name: "api_token",
        encrypted_value: @token
      })

    %{tenant: tenant, connection: connection}
  end

  test "imports accounts and transactions, then replays without duplicates", context do
    respond = fn
      %{"bank_account_id" => "acc-a", "page" => 1} -> page([transaction("tx-1")], 2)
      %{"bank_account_id" => "acc-a", "page" => 2} -> page([transaction("tx-2", credit())])
      %{"bank_account_id" => "acc-b"} -> page([])
    end

    assert {:ok, job} = run(context, [account("acc-a"), account("acc-b")], respond)
    assert job.status == :completed

    accounts = accounts(context)
    assert accounts |> Enum.map(& &1.source_id) |> Enum.sort() == ["acc-a", "acc-b"]
    main = Enum.find(accounts, &(&1.source_id == "acc-a"))
    assert {main.currency, main.mask} == {"EUR", "1234"}
    assert Decimal.equal?(main.current_balance, "1234.56")

    rows = transactions(context)

    assert [{"tx-1", "-42.12", "expense"}, {"tx-2", "100.00", "deposit"}] =
             Enum.map(rows, &{&1.source_id, Decimal.to_string(&1.amount), &1.transaction_type})

    assert Enum.all?(rows, &(&1.bank_account_id == main.id))

    assert [%{"settled" => %{"acc-a" => "2026-06-03T08:00:00.000Z"}}] = checkpoints(context)

    assert {:ok, _} =
             run(context, [account("acc-a"), account("acc-b")], fn
               %{"bank_account_id" => "acc-a"} = params ->
                 assert params["settled_at_from"] == "2026-05-27T08:00:00.000Z"
                 page([transaction("tx-2", credit())])

               %{"bank_account_id" => "acc-b"} = params ->
                 refute Map.has_key?(params, "settled_at_from")
                 page([])
             end)

    assert Enum.map(transactions(context), & &1.id) == Enum.map(rows, & &1.id)
  end

  test "a failed page resumes where it stopped", context do
    assert {:error, _, _} =
             run(context, [account("acc-a")], fn
               %{"page" => 1} -> page([transaction("tx-1")], 2)
               %{"page" => 2} -> {:error, %Req.TransportError{reason: :closed}}
             end)

    assert [%{"account" => "acc-a", "page" => 2}] = checkpoints(context)

    assert {:ok, _} =
             run(context, [account("acc-a")], fn %{"page" => 2} ->
               page([transaction("tx-2", credit())])
             end)

    assert Enum.map(transactions(context), & &1.source_id) == ["tx-1", "tx-2"]
  end

  test "an account in another currency is skipped with its transactions", context do
    assert {:ok, job} =
             run(context, [account("acc-a", %{"currency" => "USD"})], fn _ ->
               page([transaction("tx-1", %{"currency" => "USD"})])
             end)

    assert {[], []} = {accounts(context), transactions(context)}
    assert [%{"outcomes" => outcomes}] = job.config_snapshot["nativePages"]
    assert Enum.all?(outcomes, &(&1["reason"] == "qonto_unsupported_currency"))
  end

  @tag sandbox_isolation: "REPEATABLE READ"
  test "reading a posted transaction again leaves it and its journal untouched", context do
    create_default_chart(context.tenant.id)

    {user, tenant, tenant_user} =
      AccountsFixtures.user_with_tenant_fixture(%{tenant: context.tenant})

    actor = Actor.new(user, tenant, tenant_user)
    ConnectionDefaults.ensure_api_connection_id!(tenant)

    assert {:ok, _} = run(context, [account("acc-a")], fn _ -> page([transaction("tx-1")]) end)
    [bank] = accounts(context)
    [pending] = transactions(context)

    Banking.update_bank_account!(bank, %{gl_account_id: ledger_account(tenant, "bank").id},
      tenant: tenant.id,
      actor: actor
    )

    assert {:ok, posted} =
             BankTransactionMutationService.categorize_and_post(
               pending,
               %{
                 transaction_type: "expense",
                 expense_account_id: ledger_account(tenant, "expense").id
               },
               tenant,
               actor: actor,
               correlation_id: Ecto.UUID.generate(),
               executor_id: "qonto-qualification",
               idempotency_key: Ecto.UUID.generate(),
               idempotency_scope: "qonto-post",
               surface: :ui
             )

    [policy_job] =
      all_enqueued(worker: RunPoliciesWorker)
      |> Enum.filter(&(&1.args["version_id"] == posted.version_id))

    assert :ok = perform_job(RunPoliciesWorker, policy_job.args)
    journals = Ledger.list_journal_entries!(tenant: tenant.id, authorize?: false)
    assert [_] = journals

    assert {:ok, _} =
             run(context, [account("acc-a")], fn _ ->
               page([transaction("tx-1", %{"note" => "Note ajoutée après coup"})])
             end)

    renamed = account("acc-a", %{"name" => "Renommé", "status" => "closed", "balance_cents" => 0})
    assert {:ok, _} = run(context, [renamed], fn _ -> page([transaction("tx-2", credit())]) end)
    assert [%{name: "Compte acc-a", status: status} = kept] = accounts(context)
    assert to_string(status) == "active"
    assert Decimal.equal?(kept.current_balance, 0)
    assert [%{source_id: "tx-1"}, %{source_id: "tx-2"}] = transactions(context)

    assert [again, _later] = transactions(context)
    assert {again.id, again.status} == {pending.id, :posted}
    assert again.canonical_document_version_id == posted.version_id
    assert Ledger.list_journal_entries!(tenant: tenant.id, authorize?: false) == journals
  end

  defp run(context, accounts, respond) do
    assert {:ok, job, nil} =
             Imports.enqueue(context.tenant.id, context.connection.id, "bank_transactions",
               start: false
             )

    assert {:ok, job} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
    transport = &respond(&1, accounts, respond)
    Imports.run_import(job, context.tenant, http: [transport: transport])
  end

  defp respond(options, accounts, transactions) do
    assert Map.new(options[:headers])["authorization"] == @token
    assert options[:connect_options][:hostname] == "thirdparty.qonto.com"

    body =
      case URI.parse(options[:url]).path do
        "/v2/organization" -> %{"organization" => %{"bank_accounts" => accounts}}
        "/v2/transactions" -> transactions.(Map.new(options[:params]))
      end

    case body do
      {:error, _} = error -> error
      body -> {:ok, %{status: 200, headers: %{}, body: Jason.encode!(body)}}
    end
  end

  defp accounts(context),
    do: Banking.list_bank_accounts!(tenant: context.tenant.id, authorize?: false)

  defp transactions(context) do
    [tenant: context.tenant.id, authorize?: false]
    |> Banking.list_bank_transactions!()
    |> Enum.sort_by(& &1.source_id)
  end

  defp ledger_account(tenant, slot) do
    [account] =
      Ledger.list_canonical_accounts!(
        query: [filter: [slot: slot]],
        tenant: tenant.id,
        authorize?: false
      )

    account
  end

  defp checkpoints(context) do
    [cursor] =
      Import.get_sync_cursor!("qonto", "primary", "bank_transactions",
        tenant: context.tenant.id,
        authorize?: false
      )

    cursor.state["partitions"] |> Map.values() |> Enum.map(& &1["checkpoint"])
  end

  defp account(id, overrides \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "name" => "Compte #{id}",
        "iban" => "FR7616958000010000000001234",
        "currency" => "EUR",
        "balance_cents" => 123_456,
        "authorized_balance_cents" => 120_000,
        "status" => "active",
        "main" => true
      },
      overrides
    )
  end

  defp transaction(id, overrides \\ %{}) do
    Map.merge(
      %{
        "id" => id,
        "transaction_id" => "ma-societe-#{id}",
        "bank_account_id" => "acc-a",
        "amount_cents" => 4212,
        "currency" => "EUR",
        "side" => "debit",
        "operation_type" => "card",
        "status" => "completed",
        "settled_at" => "2026-06-02T12:00:00.500Z",
        "emitted_at" => "2026-06-01T09:00:00.000Z",
        "label" => "OVH SAS"
      },
      overrides
    )
  end

  defp credit do
    %{
      "amount_cents" => 10_000,
      "side" => "credit",
      "operation_type" => "income",
      "settled_at" => "2026-06-03T08:00:00.000Z",
      "label" => "Client"
    }
  end

  defp page(transactions, next \\ nil),
    do: %{"transactions" => transactions, "meta" => %{"next_page" => next}}
end
