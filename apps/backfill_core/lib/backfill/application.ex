# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias Backfill.Provenance.GlMutationRegistry

  alias Backfill.Platform.{TenantHttpBudget, VaultKeyIsolation}

  @impl true
  def start(_type, _args) do
    :ok = GlMutationRegistry.initialize_provenance_cache!()

    # OpenTelemetry instrumentation (must run before supervision tree starts)
    OpentelemetryLoggerMetadata.setup()
    setup_ecto_tracing()
    OpentelemetryOban.setup(plugin: :disabled)

    children = child_specs()

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Backfill.Supervisor]
    Supervisor.start_link(children, opts)
  end

  @doc false
  def child_specs do
    key_isolation =
      if Application.get_env(:backfill_core, :environment) == :prod,
        do: [Backfill.Release.Installation, VaultKeyIsolation],
        else: []

    [
      Backfill.Vault,
      Backfill.Repo
    ] ++
      key_isolation ++
      [
        {DNSCluster, query: Application.get_env(:backfill_core, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Backfill.PubSub},
        Backfill.Uploads.TempFiles,
        {Oban, Application.fetch_env!(:backfill_core, Oban)},
        {Registry, keys: :unique, name: Backfill.Assistant.Registry},
        {DynamicSupervisor,
         strategy: :one_for_one, name: Backfill.Assistant.Supervisor, max_children: 20},
        {Task.Supervisor, name: Backfill.Assistant.Tasks},
        TenantHttpBudget,
        {Task.Supervisor, name: Backfill.Platform.TaskSupervisor}
      ]
  end

  # Only trace Ecto queries against real application tables. Skips all
  # framework noise: transactions, Oban polling, pg_notify, nil sources.
  defp setup_ecto_tracing do
    config = [db_statement: :enabled]

    :telemetry.attach(
      {OpentelemetryEcto, [:backfill, :repo, :query]},
      [:backfill, :repo, :query],
      fn event, measurements, %{source: source} = metadata, cfg ->
        if is_binary(source) and not String.starts_with?(source, "oban_") do
          OpentelemetryEcto.handle_event(event, measurements, metadata, cfg)
        end
      end,
      config
    )
  end
end
