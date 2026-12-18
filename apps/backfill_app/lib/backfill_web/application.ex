# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias BackfillWeb.Plugs.RateLimit.Counters

  @impl true
  def start(_type, _args) do
    load_dotenv()

    if BackfillWeb.SentryReporting.enabled?() do
      _ = BackfillWeb.SentryLoggerHandler.configure()
      BackfillWeb.SentryReporting.attach()
    end

    # OpenTelemetry instrumentation (must run before supervision tree starts)
    OpentelemetryBandit.setup()
    OpentelemetryPhoenix.setup(adapter: :bandit)

    children = child_specs()

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: BackfillWeb.Supervisor]

    Supervisor.start_link(children, opts)
  end

  @doc false
  def child_specs do
    metrics =
      if Oban.config().testing == :disabled do
        [{Oban.Met, conf: Oban.config(), reporter: [auto_migrate: false]}]
      else
        []
      end

    Counters.child_specs() ++
      [BackfillWeb.Telemetry, BackfillWeb.Endpoint] ++ metrics
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    BackfillWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp load_dotenv do
    # Optional dev-only dependency; safe_concat raises when Dotenv is absent.
    # credo:disable-for-next-line Credo.Check.Warning.UnsafeToAtom
    dotenv = Module.concat(["Dotenv"])

    if Code.ensure_loaded?(dotenv) do
      dotenv.load()
    end
  end
end
