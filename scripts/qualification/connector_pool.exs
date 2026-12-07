# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# From apps/backfill_core, use MIX_ENV=test and a migrated, disposable
# backfill_pool_* database. Run with mix run --no-start and the pool size.
defmodule Backfill.Qualification.ConnectorPool do
  import Ecto.Query
  alias Backfill.{Actor, Repo, Search, TenantsFixtures}
  alias Backfill.Connectors.{Imports, Registry}
  alias Backfill.Domains.Platform
  alias Backfill.Inbound.Finance.InvoiceWorkflow
  alias Backfill.Platform.{ConnectorSyncConcurrencyPolicy, HttpAllowlist}
  alias Backfill.Resources.AuditLog
  alias Backfill.Resources.Finance.{BankAccount, BankTransaction, JournalEntry}
  alias Backfill.Test.BankConnector
  alias Backfill.Workers.{AuditLogWorker, RunPoliciesWorker}

  @writes_per_slot 60
  @readers 4
  @reads_per_reader 80

  def run(size) do
    unless Mix.env() == :test and
             String.starts_with?(System.fetch_env!("DB_NAME"), "backfill_pool_"),
           do: raise("requires a disposable backfill_pool_* test database")

    config = Application.fetch_env!(:backfill_core, Repo)

    Application.put_env(
      :backfill_core,
      Repo,
      Keyword.merge(config, pool: DBConnection.ConnectionPool, pool_size: size)
    )

    Application.put_env(:backfill_core, Registry, [
      {BankConnector, package_digest: String.duplicate("a", 64), source_revision: "pool-fixture"}
    ])

    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn _ -> [{93, 184, 216, 34}] end
    )

    {:ok, _} = Application.ensure_all_started(:backfill_core)
    Logger.configure(level: :warning)

    %{rows: [[false, false]]} =
      Repo.query!("SELECT rolsuper, rolbypassrls FROM pg_roles WHERE rolname = current_user")

    # Test config disables Oban. Read the actual release queue limits without
    # starting its cron, mail, webhook or provider workers in this fixture.
    queues =
      Path.expand("../../config/config.exs", __DIR__)
      |> Config.Reader.read!(env: :prod, target: :host)
      |> get_in([:backfill_core, Oban, :queues])

    tenant = TenantsFixtures.tenant_fixture(name: Ecto.UUID.generate(), with_default_chart: true)
    imports = for _ <- 1..Keyword.fetch!(queues, :imports), do: prepare_import(tenant)
    [{connection, _job} | _] = imports
    policy_slots = Keyword.fetch!(queues, :policy_dispatch)
    versions = for i <- 1..(6 * policy_slots), do: prepare_invoice(tenant, connection, i)

    timings = :ets.new(:pool_timings, [:duplicate_bag, :public])

    :ok =
      :telemetry.attach(
        __MODULE__,
        [:backfill, :repo, :query],
        &__MODULE__.record_query/4,
        timings
      )

    {importing, fetching} = start_imports(imports, tenant)

    policies =
      for batch <- Enum.chunk_every(versions, 6) do
        at_start(fn ->
          for version <- batch do
            :ok = post(%Oban.Job{args: %{"version_id" => version, "tenant_id" => tenant.id}}, 5)
          end
        end)
      end

    writing =
      for {queue, limit} <- Keyword.drop(queues, [:imports, :policy_dispatch]), _ <- 1..limit do
        at_start(fn -> audit_writes(tenant.id, queue) end)
      end

    actor = Actor.for_api_client(tenant, scopes: ["finance:read"])

    readers =
      for _ <- 1..@readers, do: at_start(fn -> read_invoices(tenant.id, actor, timings) end)

    tasks = policies ++ writing ++ readers
    started = System.monotonic_time(:millisecond)
    Enum.each(fetching, &send(&1, :start))
    Enum.each(tasks, &send(&1.pid, :start))
    Task.await_many(importing ++ tasks, 120_000)
    elapsed = System.monotonic_time(:millisecond) - started
    :telemetry.detach(__MODULE__)

    writes = length(writing) * @writes_per_slot
    accounts = length(importing)
    transactions = 10 * accounts

    Repo.with_tenant(tenant.id, fn ->
      expected_versions = Enum.sort(versions)

      ^expected_versions =
        from(e in JournalEntry,
          where: e.status == :posted and e.canonical_document_version_id in ^versions,
          select: e.canonical_document_version_id
        )
        |> Repo.all()
        |> Enum.sort()

      ^accounts = Repo.aggregate(BankAccount, :count)
      ^transactions = Repo.aggregate(BankTransaction, :count)

      ^writes =
        Repo.aggregate(from(a in AuditLog, where: a.action == "qualification.write"), :count)
    end)

    searches = @readers * @reads_per_reader
    ^searches = length(:ets.lookup(timings, :interactive))
    errors = :ets.lookup(timings, :query_error) |> Enum.frequencies_by(&elem(&1, 1))

    IO.inspect(
      %{
        pool: size,
        queue_slots: Enum.sum(Keyword.values(queues)),
        import_workers: length(importing),
        policy_workers: length(policies),
        audit_write_workers: length(writing),
        imported: accounts + transactions,
        posted: length(versions),
        audit_writes: writes,
        interactive_reads: searches,
        connection_errors: Map.get(errors, :connection, 0),
        serialization_failures: Map.get(errors, :serialization_failure, 0),
        other_query_errors: Map.drop(errors, [:connection, :serialization_failure]),
        elapsed_ms: elapsed,
        checkout_p95_ms: percentile(timings, :checkout),
        interactive_p95_ms: percentile(timings, :interactive)
      },
      label: "pool measurement"
    )

    [] = Map.keys(errors) -- [:serialization_failure]
  end

  # Park each import at its first HTTP page without a checked-out connection.
  defp start_imports(imports, tenant) do
    owner = self()

    importing =
      for {_connection, job} <- imports do
        Task.async(fn ->
          {:ok, %{status: :completed, items_imported: 11}} =
            Imports.run_import(job, tenant, http: [transport: &page(&1, owner, job.id)])
        end)
      end

    fetching =
      for _ <- importing do
        receive do
          {:fetching, pid} -> pid
        after
          10_000 -> raise "import did not reach the provider"
        end
      end

    {importing, fetching}
  end

  # Drive each remaining configured slot with back-to-back tenant-scoped
  # writes. This measures aggregate DB pressure without making outbound calls.
  defp audit_writes(tenant_id, queue) do
    job = %Oban.Job{
      args: %{
        "tenant_id" => tenant_id,
        "action" => "qualification.write",
        "summary" => "Synthetic queue load",
        "actor_type" => "system",
        "resource_type" => Atom.to_string(queue)
      }
    }

    for _ <- 1..@writes_per_slot, do: :ok = AuditLogWorker.perform(job)
  end

  defp read_invoices(tenant_id, actor, timings) do
    for _ <- 1..@reads_per_reader do
      {elapsed, %{invoices: [_ | _]}} =
        :timer.tc(fn -> Search.recent(tenant_id, actor, :invoices) end)

      :ets.insert(timings, {:interactive, elapsed})
      Process.sleep(10)
    end
  end

  defp at_start(work) do
    Task.async(fn ->
      receive do
        :start -> work.()
      after
        10_000 -> raise "worker start timed out"
      end
    end)
  end

  defp prepare_import(tenant) do
    connection =
      Platform.create_connection!(
        %{
          connector: BankConnector.descriptor().key,
          connection_id: Ecto.UUID.generate(),
          label: "Pool rehearsal"
        },
        tenant: tenant.id,
        authorize?: false
      )

    {:ok, job, nil} = Imports.enqueue(tenant.id, connection.id, "bank_transactions", start: false)
    {:ok, job} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
    {connection, job}
  end

  defp prepare_invoice(tenant, connection, i) do
    payload = %{
      "invoice_id" => "pool-#{i}",
      "connection_id" => connection.id,
      "document_date" => "2026-07-01",
      "total_amount" => "100.00",
      "currency" => "USD",
      "lines" => [%{"description" => "Synthetic sale", "amount" => "100.00"}]
    }

    {:ok, result} =
      InvoiceWorkflow.process(tenant, %{"document_type" => "invoice", "payload" => payload})

    result.document_version_id
  end

  # A concurrent first insert of a shared manifest may require a fresh snapshot.
  # Oban retries this transient result in production.
  defp post(job, remaining) do
    case RunPoliciesWorker.perform(job) do
      {:error, {:policy_execution_failed, :execution_manifest_busy}} when remaining > 0 ->
        Process.sleep(25)
        post(job, remaining - 1)

      result ->
        result
    end
  end

  def record_query(_, measurements, %{result: result}, timings) do
    if wait = measurements[:queue_time] do
      :ets.insert(timings, {:checkout, System.convert_time_unit(wait, :native, :microsecond)})
    end

    case result do
      {:error, %DBConnection.ConnectionError{}} ->
        :ets.insert(timings, {:query_error, :connection})

      {:error, %Postgrex.Error{postgres: %{code: code}}} ->
        :ets.insert(timings, {:query_error, code})

      {:error, _} ->
        :ets.insert(timings, {:query_error, :other})

      _ ->
        :ok
    end
  end

  defp percentile(timings, key) do
    values = :ets.lookup(timings, key) |> Enum.map(&elem(&1, 1)) |> Enum.sort()
    Enum.at(values, ceil(length(values) * 0.95) - 1) / 1000
  end

  defp page(opts, owner, job_id) do
    if Repo.checked_out?(), do: raise("provider callback retained a database connection")
    page = String.to_integer(opts[:params]["after"] || "0") + 1

    if page == 1 do
      send(owner, {:fetching, self()})

      receive do
        :start -> :ok
      after
        10_000 -> raise "provider start timed out"
      end
    end

    # Three concurrent imports share the production ten-request tenant budget.
    Process.sleep(400)

    account = %{
      "document_type" => "bank_account",
      "source_id" => "credit-#{job_id}",
      "payload" => %{
        "name" => "Synthetic card",
        "institution_name" => "Fixture",
        "account_type" => "credit_card",
        "currency" => "USD"
      }
    }

    transaction = %{
      "document_type" => "bank_transaction",
      "source_id" => "charge-#{job_id}-#{page}",
      "bank_account_source_id" => "credit-#{job_id}",
      "payload" => %{
        "amount" => "12.34",
        "currency" => "USD",
        "posted_at" => "2026-07-01T00:00:00Z",
        "description" => "Synthetic purchase",
        "transaction_type" => "credit_card_charge"
      }
    }

    records = if page == 1, do: [account, transaction], else: [transaction]

    {:ok,
     %{
       status: 200,
       headers: %{},
       body: %{"records" => records, "next" => to_string(page), "done" => page == 10}
     }}
  end
end

[size] = System.argv()
Backfill.Qualification.ConnectorPool.run(String.to_integer(size))
