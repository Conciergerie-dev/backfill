# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

# This consuming-project check intentionally uses host internals only to arrange
# fixtures and inspect durable results. The connector package itself uses the
# public contract exclusively.
defmodule BackfillInstance.Qualification do
  alias Backfill.Connectors.{Imports, Registry}
  alias Backfill.Domains.{Banking, Import, Platform}
  alias Backfill.Platform.{ConnectorSyncConcurrencyPolicy, HttpAllowlist}

  def run(stage, evidence_path) do
    unless Mix.env() == :test and
             String.starts_with?(System.fetch_env!("DB_NAME"), "backfill_connector_") do
      raise "qualification requires MIX_ENV=test and a dedicated backfill_connector_* database"
    end

    # A real connection pool keeps evidence durable across independent builds.
    # This script is invoked with --no-start so the override precedes Repo startup.
    repo_config = Application.fetch_env!(:backfill_core, Backfill.Repo)

    Application.put_env(
      :backfill_core,
      Backfill.Repo,
      Keyword.put(repo_config, :pool, DBConnection.ConnectionPool)
    )

    {:ok, _applications} = Application.ensure_all_started(:backfill_instance)
    Logger.configure(level: :warning)

    Application.put_env(:backfill_core, HttpAllowlist,
      resolver_fun: fn _host -> [{93, 184, 216, 34}] end
    )

    {:ok, registry} = Registry.configured()
    {:ok, registration} = Registry.fetch(registry, "example_bank")
    entries = Application.fetch_env!(:backfill_core, Registry)
    {:error, _incompatible_host} = Registry.build(entries, host_version: "999.0.0")

    {tenant, connection, before} = load_fixture(stage, evidence_path)
    before_snapshot = snapshot(tenant, connection)

    if before do
      unchanged =
        Map.take(before_snapshot, ["account_ids", "transaction_ids", "cursor", "config"])

      expected = Map.take(before, ["account_ids", "transaction_ids", "cursor", "config"])
      unless unchanged == expected, do: raise("persisted state changed before resumed import")

      changed_digest? = before["package_digest"] != registration.identity["package_digest"]
      extraction? = stage == "resume" and System.get_env("BACKFILL_SDK_EXTRACTION") == "true"
      unless changed_digest? == extraction?, do: raise("unexpected connector package digest")

      if stage == "resume" do
        {:ok, queued} =
          Backfill.Imports.get_import(before["queued_job_id"], tenant.id, authorize?: false)

        :pending = queued.status

        if before["host_revision"] != System.fetch_env!("BACKFILL_REVISION") do
          {:error, :connection_or_implementation_changed} = Imports.runnable(queued)
        end

        {:ok, %{status: :cancelled}} =
          Backfill.Imports.cancel_import(queued.id, tenant.id, authorize?: false)
      end
    end

    http = [transport: &fixture_response/1]

    {:ok, _connection_status} =
      Imports.test_connection(tenant.id, connection.id, http: http)

    {:ok, job, nil} =
      Imports.enqueue(tenant.id, connection.id, "transactions", start: false)

    {:ok, started} = ConnectorSyncConcurrencyPolicy.start_import_job(job)
    {:ok, _completed} = Imports.run_import(started, tenant, http: http)

    after_snapshot = snapshot(tenant, connection)
    expected_transactions = if stage == "init", do: 1, else: 2
    unless map_size(after_snapshot["account_ids"]) == 1, do: raise("account duplicated")

    unless map_size(after_snapshot["transaction_ids"]) == expected_transactions,
      do: raise("transaction replay or continuation failed")

    expected_amounts =
      if stage == "init",
        do: %{"charge-1" => "-12.34"},
        else: %{"charge-1" => "-12.34", "charge-2" => "-56.78"}

    unless after_snapshot["amounts"] == expected_amounts,
      do: raise("canonical amounts changed")

    expected_cursor = if stage == "init", do: "page-1", else: "page-2"
    unless after_snapshot["cursor"] == expected_cursor, do: raise("checkpoint did not commit")

    if before do
      unless before["account_ids"] == after_snapshot["account_ids"],
        do: raise("account UUID changed after rebuild")

      Enum.each(before["transaction_ids"], fn {source_id, id} ->
        unless after_snapshot["transaction_ids"][source_id] == id,
          do: raise("transaction UUID changed after rebuild")
      end)
    end

    queued_id =
      if stage == "init" do
        {:ok, pending, nil} =
          Imports.enqueue(tenant.id, connection.id, "transactions", start: false)

        pending.id
      end

    evidence =
      Map.merge(after_snapshot, %{
        "tenant_id" => tenant.id,
        "connection_id" => connection.id,
        "package_digest" => registration.identity["package_digest"],
        "queued_job_id" => queued_id,
        "host_revision" => System.fetch_env!("BACKFILL_REVISION"),
        "stage" => stage
      })

    File.mkdir_p!(Path.dirname(evidence_path))
    File.write!(evidence_path, Jason.encode!(evidence, pretty: true))

    IO.puts(
      "External connector #{stage}: stable identity, checkpoint and dependency resolution passed"
    )
  end

  defp load_fixture("init", _path) do
    id = Ecto.UUID.generate()

    tenant =
      Platform.create_tenant!(
        %{id: id, name: "External connector qualification", slug: "connector-#{id}"},
        tenant: id,
        authorize?: false
      )

    connection =
      Platform.create_connection!(
        %{
          connector: "example_bank",
          connection_id: Ecto.UUID.generate(),
          label: "Separate package",
          config: %{"settings" => %{"account_id" => "credit-1"}},
          sync_settings: %{"transactions" => %{"enabled" => true}}
        },
        tenant: tenant.id,
        authorize?: false
      )

    {tenant, connection, nil}
  end

  defp load_fixture(stage, path) when stage in ["resume", "replay"] do
    evidence = path |> File.read!() |> Jason.decode!()

    tenant =
      Platform.get_tenant!(evidence["tenant_id"],
        tenant: evidence["tenant_id"],
        authorize?: false
      )

    connection =
      Platform.get_connection!(evidence["connection_id"], tenant: tenant.id, authorize?: false)

    {tenant, connection, evidence}
  end

  defp snapshot(tenant, connection) do
    options = [tenant: tenant.id, authorize?: false]
    accounts = Banking.list_bank_accounts!(options)
    transactions = Banking.list_bank_transactions!(options)

    account_ids = MapSet.new(accounts, & &1.id)

    unless Enum.all?(
             transactions,
             &(&1.currency == "USD" and MapSet.member?(account_ids, &1.bank_account_id))
           ),
           do: raise("dependent transactions did not resolve to the imported account")

    cursor =
      Import.get_sync_cursor!("example_bank", connection.connection_id, "transactions", options)
      |> List.wrap()
      |> List.first()

    %{
      "account_ids" => Map.new(accounts, &{&1.source_id, &1.id}),
      "transaction_ids" => Map.new(transactions, &{&1.source_id, &1.id}),
      "amounts" => Map.new(transactions, &{&1.source_id, Decimal.to_string(&1.amount, :normal)}),
      "cursor" => cursor && cursor.cursor_value,
      "config" => connection.config
    }
  end

  defp fixture_response(options) do
    path = options |> Keyword.fetch!(:url) |> URI.parse() |> Map.fetch!(:path)

    body =
      case path do
        "/status" ->
          %{"connected" => true}

        "/pages" ->
          after_cursor = options |> Keyword.get(:params, %{}) |> Map.get("after")

          :example_bank
          |> Application.app_dir("priv/fixtures/pages.json")
          |> File.read!()
          |> Jason.decode!()
          |> Map.fetch!(after_cursor || "initial")
      end

    {:ok, %{status: 200, headers: %{}, body: body}}
  end
end

[stage, evidence_path] = System.argv()
BackfillInstance.Qualification.run(stage, evidence_path)
