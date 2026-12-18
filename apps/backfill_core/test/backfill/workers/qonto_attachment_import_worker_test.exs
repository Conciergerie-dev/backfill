# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.QontoAttachmentImportWorkerTest do
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query
  import ExUnit.CaptureLog

  alias Backfill.Connectors.Registry
  alias Backfill.Documents.{Deposit, QontoAttachments}
  alias Backfill.Domains.Platform
  alias Backfill.Platform.TenantHttpBudget
  alias Backfill.Repo
  alias Backfill.Resources.Finance.{BankAccount, BankTransaction}
  alias Backfill.{Secrets, TenantsFixtures}
  alias Backfill.Test.QontoStubConnector
  alias Backfill.Workers.QontoAttachmentImportWorker

  @pdf "%PDF-1.4\nJustificatif tardif\n"

  setup do
    original_registry = Application.get_env(:backfill_core, Registry, [])
    original_mistral = Application.get_env(:backfill, Backfill.MistralClient)
    original_qonto_attachments = Application.get_env(:backfill_core, QontoAttachments)
    original_worker = Application.get_env(:backfill_core, QontoAttachmentImportWorker)

    TenantHttpBudget.reset()

    Application.put_env(:backfill_core, Registry, [
      {QontoStubConnector,
       package_digest: String.duplicate("b", 64), source_revision: "qonto-stub"}
    ])

    Application.put_env(:backfill, Backfill.MistralClient, api_key: "synthetic-key")

    Application.put_env(:backfill_core, QontoAttachments,
      req_options: [plug: {Req.Test, __MODULE__}]
    )

    Req.Test.stub(__MODULE__, fn conn ->
      Plug.Conn.send_resp(conn, 200, @pdf <> conn.request_path)
    end)

    start_supervised!(%{
      id: __MODULE__.TransportState,
      start:
        {Agent, :start_link,
         [
           fn -> %{calls: [], responder: fn _source_id -> ok_attachments([]) end} end,
           [name: __MODULE__.TransportState]
         ]}
    })

    Application.put_env(:backfill_core, QontoAttachmentImportWorker,
      http: [transport: &qonto_transport/1]
    )

    on_exit(fn ->
      Application.put_env(:backfill_core, Registry, original_registry)
      restore(:backfill, Backfill.MistralClient, original_mistral)
      restore(:backfill_core, QontoAttachments, original_qonto_attachments)
      restore(:backfill_core, QontoAttachmentImportWorker, original_worker)
    end)

    :ok
  end

  test "the cross-tenant run enqueues one job per tenant" do
    tenant = TenantsFixtures.tenant_fixture()
    assert :ok = perform_job(QontoAttachmentImportWorker, %{all_tenants: true})
    assert_enqueued(worker: QontoAttachmentImportWorker, args: %{"tenant_id" => tenant.id})
  end

  test "the cross-tenant recheck run enqueues one recheck job per tenant" do
    tenant = TenantsFixtures.tenant_fixture()
    assert :ok = perform_job(QontoAttachmentImportWorker, %{all_tenants: true, mode: "recheck"})

    assert_enqueued(
      worker: QontoAttachmentImportWorker,
      args: %{"tenant_id" => tenant.id, "mode" => "recheck"}
    )
  end

  test "a tenant without a Qonto connection has nothing to bring in" do
    tenant = TenantsFixtures.tenant_fixture()
    assert :ok = perform_job(QontoAttachmentImportWorker, %{tenant_id: tenant.id})
    refute_enqueued(worker: QontoAttachmentImportWorker, args: %{"tenant_id" => tenant.id})

    assert :ok =
             perform_job(QontoAttachmentImportWorker, %{tenant_id: tenant.id, mode: "recheck"})

    refute_enqueued(
      worker: QontoAttachmentImportWorker,
      args: %{"tenant_id" => tenant.id, "mode" => "recheck"}
    )
  end

  test "recheck paginates in batches of 25 spaced 60s apart through real HTTP budget, imports late attachments without mutating posted rows, and stops cleanly" do
    {tenant, account} = qonto_tenant!()
    base = DateTime.add(DateTime.utc_now(), -10, :day)

    txns =
      for idx <- 1..27 do
        status =
          case idx do
            3 -> :posted
            26 -> :reconciled
            _ -> :pending
          end

        transaction!(tenant, account, "tx-#{idx}", DateTime.add(base, -idx * 60, :second),
          status: status
        )
      end

    posted_txn = Enum.at(txns, 2)
    reconciled_txn = Enum.at(txns, 25)
    batch1_last = Enum.at(txns, 24)

    set_responder(fn
      "tx-3" -> ok_attachments([qonto_attachment("att-late-3")])
      "tx-26" -> ok_attachments([qonto_attachment("att-late-26")])
      _other -> ok_attachments([])
    end)

    before_perform = DateTime.utc_now()

    assert :ok =
             perform_job(QontoAttachmentImportWorker, %{
               "tenant_id" => tenant.id,
               "mode" => "recheck"
             })

    after_perform = DateTime.utc_now()

    assert length(recorded_calls()) == 25
    assert Deposit.get_by_external_reference(tenant, "qonto:att-late-3") != nil
    assert Deposit.get_by_external_reference(tenant, "qonto:att-late-26") == nil

    [next_job] =
      all_enqueued(worker: QontoAttachmentImportWorker)
      |> Enum.filter(&(&1.args["tenant_id"] == tenant.id and &1.args["mode"] == "recheck"))

    assert next_job.args == %{
             "tenant_id" => tenant.id,
             "mode" => "recheck",
             "cursor" => %{
               "posted_at" => DateTime.to_iso8601(batch1_last.posted_at),
               "id" => batch1_last.id
             }
           }

    # Compare against wall-clock bounds around perform_job rather than inserted_at
    # (Postgres now() stays pinned to the Ecto sandbox transaction start).
    assert DateTime.diff(next_job.scheduled_at, before_perform, :second) >= 59
    assert DateTime.diff(next_job.scheduled_at, after_perform, :second) <= 61

    # Execute second batch with exact enqueued args
    assert :ok = perform_job(QontoAttachmentImportWorker, next_job.args)

    calls = recorded_calls()
    assert length(calls) == 27
    assert length(Enum.uniq(calls)) == 27
    assert Deposit.get_by_external_reference(tenant, "qonto:att-late-26") != nil

    # No third batch scheduled
    remaining_jobs =
      all_enqueued(worker: QontoAttachmentImportWorker)
      |> Enum.filter(&(&1.args["tenant_id"] == tenant.id and &1.args["mode"] == "recheck"))

    assert length(remaining_jobs) == 1

    # Posted and reconciled BankTransaction rows were never mutated
    for original <- [posted_txn, reconciled_txn] do
      reloaded = Repo.with_tenant(tenant.id, fn -> Repo.get!(BankTransaction, original.id) end)
      assert reloaded.metadata == original.metadata
      assert reloaded.updated_at == original.updated_at
    end
  end

  test "recheck terminates without looping on an exact batch of 25 empty responses" do
    {tenant, account} = qonto_tenant!()
    base = DateTime.add(DateTime.utc_now(), -10, :day)

    for idx <- 1..25 do
      transaction!(tenant, account, "tx-exact-#{idx}", DateTime.add(base, -idx * 60, :second))
    end

    assert :ok =
             perform_job(QontoAttachmentImportWorker, %{
               "tenant_id" => tenant.id,
               "mode" => "recheck"
             })

    [next_job] =
      all_enqueued(worker: QontoAttachmentImportWorker)
      |> Enum.filter(&(&1.args["tenant_id"] == tenant.id and &1.args["mode"] == "recheck"))

    assert :ok = perform_job(QontoAttachmentImportWorker, next_job.args)
    assert length(recorded_calls()) == 25

    jobs =
      all_enqueued(worker: QontoAttachmentImportWorker)
      |> Enum.filter(&(&1.args["tenant_id"] == tenant.id and &1.args["mode"] == "recheck"))

    assert length(jobs) == 1
  end

  test "recheck stops cleanly on Qonto rate limit without advancing cursor past the failure" do
    {tenant, account} = qonto_tenant!()
    base = DateTime.add(DateTime.utc_now(), -10, :day)

    for idx <- 1..26 do
      transaction!(tenant, account, "tx-err-#{idx}", DateTime.add(base, -idx * 60, :second))
    end

    set_responder(fn
      "tx-err-4" -> {:ok, %{status: 429, headers: %{}, body: ""}}
      _other -> ok_attachments([])
    end)

    log =
      capture_log(fn ->
        assert :ok =
                 perform_job(QontoAttachmentImportWorker, %{
                   "tenant_id" => tenant.id,
                   "mode" => "recheck"
                 })
      end)

    assert log =~ "throttled"
    assert recorded_calls() == ["tx-err-1", "tx-err-2", "tx-err-3", "tx-err-4"]

    refute_enqueued(
      worker: QontoAttachmentImportWorker,
      args: %{"tenant_id" => tenant.id, "mode" => "recheck"}
    )
  end

  test "recheck skips permanently refused attachments and still advances cursor to next batch" do
    {tenant, account} = qonto_tenant!()
    base = DateTime.add(DateTime.utc_now(), -10, :day)

    txns =
      for idx <- 1..26 do
        transaction!(tenant, account, "tx-skip-#{idx}", DateTime.add(base, -idx * 60, :second))
      end

    too_large_txn = Enum.at(txns, 1)
    bad_host_txn = Enum.at(txns, 2)
    batch1_last = Enum.at(txns, 24)
    too_large_body = :binary.copy("a", 20 * 1024 * 1024 + 1)

    Req.Test.stub(__MODULE__, fn conn ->
      if conn.request_path == "/att-too-large" do
        Plug.Conn.send_resp(conn, 200, too_large_body)
      else
        Plug.Conn.send_resp(conn, 200, @pdf <> conn.request_path)
      end
    end)

    set_responder(fn
      "tx-skip-2" ->
        ok_attachments([qonto_attachment("att-too-large")])

      "tx-skip-3" ->
        ok_attachments([
          Map.put(qonto_attachment("att-bad-host"), "url", "https://evil.example/att-bad-host")
        ])

      "tx-skip-4" ->
        ok_attachments([qonto_attachment("att-valid-4")])

      _other ->
        ok_attachments([])
    end)

    log =
      capture_log(fn ->
        assert :ok =
                 perform_job(QontoAttachmentImportWorker, %{
                   "tenant_id" => tenant.id,
                   "mode" => "recheck"
                 })
      end)

    assert length(recorded_calls()) == 25
    assert Deposit.get_by_external_reference(tenant, "qonto:att-too-large") == nil
    assert Deposit.get_by_external_reference(tenant, "qonto:att-bad-host") == nil
    assert Deposit.get_by_external_reference(tenant, "qonto:att-valid-4") != nil
    assert log =~ "attachment_too_large"
    assert log =~ "attachment_host_refused"
    assert log =~ "tenant_id=#{tenant.id}"
    assert log =~ "bank_transaction_id=#{too_large_txn.id}"
    assert log =~ "bank_transaction_id=#{bad_host_txn.id}"

    [next_job] =
      all_enqueued(worker: QontoAttachmentImportWorker)
      |> Enum.filter(&(&1.args["tenant_id"] == tenant.id and &1.args["mode"] == "recheck"))

    assert next_job.args["cursor"] == %{
             "posted_at" => DateTime.to_iso8601(batch1_last.posted_at),
             "id" => batch1_last.id
           }
  end

  test "6-hour pass does not reschedule in a 60s loop when all 25 pending transactions are permanently refused" do
    {tenant, account} = qonto_tenant!()
    base = DateTime.add(DateTime.utc_now(), -5, :day)

    for idx <- 1..25 do
      transaction!(
        tenant,
        account,
        "tx-6h-refused-#{idx}",
        DateTime.add(base, -idx * 60, :second),
        attachment_count: 1
      )
    end

    set_responder(fn source_id ->
      ok_attachments([
        Map.put(qonto_attachment("att-#{source_id}"), "url", "https://evil.example/#{source_id}")
      ])
    end)

    capture_log(fn ->
      assert :ok = perform_job(QontoAttachmentImportWorker, %{"tenant_id" => tenant.id})
    end)

    assert length(recorded_calls()) == 25
    refute_enqueued(worker: QontoAttachmentImportWorker, args: %{"tenant_id" => tenant.id})
  end

  test "recheck cancels jobs with a malformed cursor" do
    {tenant, _account} = qonto_tenant!()

    assert {:cancel, :invalid_cursor} =
             perform_job(QontoAttachmentImportWorker, %{
               "tenant_id" => tenant.id,
               "mode" => "recheck",
               "cursor" => %{"posted_at" => "not-a-date", "id" => "not-a-uuid"}
             })
  end

  defp qonto_tenant! do
    tenant = TenantsFixtures.tenant_fixture()
    secret_ref = Ecto.UUID.generate()

    Platform.create_connection!(
      %{
        connector: "qonto",
        connection_id: "qonto-#{System.unique_integer([:positive])}",
        label: "Qonto",
        secret_ref: secret_ref
      },
      tenant: tenant.id,
      authorize?: false
    )

    {:ok, _secret} =
      Secrets.create_secret(%{
        tenant_id: tenant.id,
        connector: "qonto",
        ref: secret_ref,
        name: "api_token",
        encrypted_value: "org-slug:secret-key"
      })

    account =
      Ash.create!(
        BankAccount,
        %{
          tenant_id: tenant.id,
          source_system: "qonto",
          source_id: "acc-#{System.unique_integer([:positive])}",
          institution_name: "Qonto",
          name: "Compte principal",
          account_type: "checking",
          currency: "EUR"
        },
        tenant: tenant.id
      )

    {tenant, account}
  end

  defp transaction!(tenant, account, source_id, posted_at, opts \\ []) do
    txn =
      Ash.create!(
        BankTransaction,
        %{
          tenant_id: tenant.id,
          bank_account_id: account.id,
          source_system: "qonto",
          source_id: source_id,
          amount: Decimal.new("-25.00"),
          currency: "EUR",
          posted_at: posted_at,
          description: "OVH SAS",
          transaction_type: Keyword.get(opts, :transaction_type, "expense"),
          status: :pending,
          metadata: %{
            "nativeMetadata" => %{
              "qonto" => %{"attachmentCount" => Keyword.get(opts, :attachment_count, 0)}
            }
          }
        },
        tenant: tenant.id
      )

    case Keyword.get(opts, :status, :pending) do
      :pending ->
        txn

      status ->
        Repo.with_tenant(tenant.id, fn ->
          from(bt in BankTransaction, where: bt.id == ^txn.id)
          |> Repo.update_all(set: [status: status])

          Repo.get!(BankTransaction, txn.id)
        end)
    end
  end

  defp qonto_transport(options) do
    url = Keyword.fetch!(options, :url)

    [source_id] =
      Regex.run(~r|/v2/transactions/([^/]+)/attachments$|, url, capture: :all_but_first)

    Agent.get_and_update(__MODULE__.TransportState, fn %{calls: calls, responder: responder} =
                                                         state ->
      {responder.(source_id), %{state | calls: calls ++ [source_id]}}
    end)
  end

  defp ok_attachments(items) do
    {:ok, %{status: 200, headers: %{}, body: Jason.encode!(%{"attachments" => items})}}
  end

  defp qonto_attachment(id) do
    %{
      "id" => id,
      "file_name" => "facture-#{id}.pdf",
      "file_content_type" => "application/pdf",
      "url" => "https://qonto.s3.eu-west-3.amazonaws.com/#{id}"
    }
  end

  defp set_responder(fun) do
    Agent.update(__MODULE__.TransportState, fn state -> %{state | responder: fun} end)
  end

  defp recorded_calls do
    Agent.get(__MODULE__.TransportState, & &1.calls)
  end

  defp restore(app, key, nil), do: Application.delete_env(app, key)
  defp restore(app, key, value), do: Application.put_env(app, key, value)
end
