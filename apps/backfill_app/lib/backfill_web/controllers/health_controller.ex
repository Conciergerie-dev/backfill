# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.HealthController do
  @moduledoc """
  Health check endpoints for operational monitoring.

  - `/health` - Liveness probe (always returns 200 if app is running)
  - `/ready` - Readiness probe (checks DB and Oban connectivity)
  """
  use BackfillWeb, :controller

  alias Backfill.Repo

  @doc """
  Liveness check - returns 200 OK if the application is running.

  This endpoint should always succeed if the HTTP server is responsive.
  Use this for load balancer health checks and container orchestration liveness probes.
  """
  def health(conn, _params) do
    json(conn, %{status: "ok", timestamp: DateTime.utc_now()})
  end

  @doc """
  Readiness check - returns 200 OK only if all critical dependencies are ready.

  Checks:
  - Database connection
  - Oban queue connectivity

  Returns 503 Service Unavailable if any check fails.
  Use this for load balancer readiness checks and deployment readiness gates.
  """
  def ready(conn, _params) do
    checks = %{
      database: check_database(),
      oban: check_oban()
    }

    all_healthy = Enum.all?(checks, fn {_name, status} -> status == :ok end)

    if all_healthy do
      json(conn, %{
        status: "ready",
        checks: format_checks(checks),
        timestamp: DateTime.utc_now()
      })
    else
      conn
      |> put_status(:service_unavailable)
      |> json(%{
        status: "not_ready",
        checks: format_checks(checks),
        timestamp: DateTime.utc_now()
      })
    end
  end

  defp check_database do
    Repo.query!("SELECT 1", [])
    :ok
  rescue
    _ -> :error
  end

  defp check_oban do
    _config = Oban.config(Oban)
    :ok
  rescue
    _ -> :error
  end

  defp format_checks(checks) do
    Map.new(checks, fn {name, status} ->
      {name, %{status: to_string(status)}}
    end)
  end
end
