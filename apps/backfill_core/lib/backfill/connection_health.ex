# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ConnectionHealth do
  @moduledoc """
  Connection health tracking and monitoring.

  Tracks the health status of tenant connections based on sync success/failure patterns:
  - `healthy`: Connection is working normally
  - `degraded`: Recent failures detected (3-4 consecutive failures)
  - `unhealthy`: Persistent failures (5+ consecutive failures)
  - `setup_failed`: Never had a successful sync (authentication or configuration issue)
  - `unknown`: Health status not yet determined

  ## Health Status Thresholds

  - **Setup failure**: 1+ failures with no successful syncs → `:setup_failed`
  - **Degraded**: 3-4 consecutive failures → `:degraded`
  - **Unhealthy**: 5+ consecutive failures → `:unhealthy`
  - **Healthy**: Successful sync resets failures → `:healthy`

  ## Usage

      # After successful import
      ConnectionHealth.record_success(connection, tenant_id)

      # After failed import
      ConnectionHealth.record_failure(connection, error_message, tenant_id)

      # Get unhealthy connections for a tenant
      ConnectionHealth.unhealthy_connections(tenant_id)
  """

  require Logger

  alias Ash
  alias Backfill.Resources.TenantConnection

  @doc """
  Records a successful sync for a connection.

  This will:
  - Set health status to `:healthy`
  - Reset consecutive failures to 0
  - Set `first_successful_sync_at` if this is the first success
  - Clear any previous error messages
  """
  def record_success(connection, tenant_id) do
    old_status = connection.health_status

    updated =
      connection
      |> Ash.Changeset.for_update(:record_successful_sync, %{})
      |> Ash.update!(tenant: tenant_id)

    maybe_notify_health_change(old_status, updated.health_status, updated, tenant_id)

    updated
  end

  @doc """
  Records a failed sync for a connection.

  This will:
  - Increment consecutive failures
  - Update health status based on failure count and history
  - Store the error message
  - Update last health check timestamp
  """
  def record_failure(connection, error_message, tenant_id, opts \\ []) do
    error_class = Keyword.get(opts, :error_class)
    old_status = connection.health_status

    updated =
      connection
      |> Ash.Changeset.for_update(:record_failed_sync, %{
        last_error_class: error_class && to_string(error_class),
        last_sync_error: truncate_error(error_message)
      })
      |> Ash.update!(tenant: tenant_id)

    maybe_notify_health_change(old_status, updated.health_status, updated, tenant_id)

    updated
  end

  @doc """
  Gets all unhealthy connections for a tenant.

  Returns connections with status `:degraded`, `:unhealthy`, or `:setup_failed`.
  """
  def unhealthy_connections(tenant_id) do
    import Ash.Query

    TenantConnection
    |> filter(health_status in [:degraded, :unhealthy, :setup_failed])
    |> Ash.Query.sort(consecutive_failures: :desc)
    |> Ash.read!(tenant: tenant_id)
  end

  @doc """
  Gets connections that need setup (never had a successful sync).
  """
  def setup_failed_connections(tenant_id) do
    import Ash.Query

    TenantConnection
    |> filter(health_status == :setup_failed)
    |> Ash.Query.sort(inserted_at: :desc)
    |> Ash.read!(tenant: tenant_id)
  end

  @doc """
  Gets connections that were previously healthy but are now failing.
  """
  def degraded_connections(tenant_id) do
    import Ash.Query

    TenantConnection
    |> filter(health_status in [:degraded, :unhealthy])
    |> filter(not is_nil(first_successful_sync_at))
    |> Ash.Query.sort(consecutive_failures: :desc)
    |> Ash.read!(tenant: tenant_id)
  end

  @doc """
  Counts unhealthy connections for a tenant.
  """
  def count_unhealthy(tenant_id) do
    import Ash.Query

    TenantConnection
    |> filter(health_status in [:degraded, :unhealthy, :setup_failed])
    |> Ash.Query.select([:id])
    |> Ash.read!(tenant: tenant_id)
    |> length()
  end

  @doc """
  Gets health summary statistics for a tenant.

  Returns a map with counts for each health status.
  """
  def health_summary(tenant_id) do
    connections = Ash.read!(TenantConnection, tenant: tenant_id)

    Enum.reduce(
      connections,
      %{
        healthy: 0,
        degraded: 0,
        unhealthy: 0,
        setup_failed: 0,
        unknown: 0,
        total: 0
      },
      fn %{health_status: status} = _conn, acc ->
        acc
        |> Map.update!(status, &(&1 + 1))
        |> Map.update!(:total, &(&1 + 1))
      end
    )
  end

  # Private helpers

  defp maybe_notify_health_change(old_status, new_status, _connection, _tenant_id)
       when old_status == new_status,
       do: :ok

  defp maybe_notify_health_change(_old_status, :setup_failed, connection, tenant_id) do
    emit_health_transition_telemetry(:setup_failed, connection, tenant_id)

    Backfill.Notifications.notify_admins!(tenant_id, %{
      type: :connection_setup_failed,
      title: "Connection setup failed: #{connection.label || connection.connector}",
      body:
        "#{connection.label || connection.connector} has not completed a successful sync yet. Check the connection setup.",
      severity: :critical,
      link: "/connectors",
      metadata: %{
        connection_id: connection.id,
        connection_name: connection.label || connection.connector,
        consecutive_failures: connection.consecutive_failures,
        last_error_summary: connection.last_error_class
      }
    })
  rescue
    e -> Logger.warning("Failed to send setup failure notification: #{inspect(e)}")
  end

  defp maybe_notify_health_change(_old_status, :degraded, connection, tenant_id) do
    Backfill.Notifications.notify!(tenant_id, %{
      type: :connection_degraded,
      title: "Connection degraded: #{connection.label || connection.connector}",
      body: "#{connection.label || connection.connector} is experiencing repeated failures",
      severity: :warning,
      link: "/connectors",
      metadata: %{
        connection_id: connection.id,
        connection_name: connection.label || connection.connector,
        consecutive_failures: connection.consecutive_failures,
        last_error_summary: connection.last_error_class,
        last_success_at: connection.last_success_at
      }
    })
  rescue
    e -> Logger.warning("Failed to send health notification: #{inspect(e)}")
  end

  defp maybe_notify_health_change(_old_status, :unhealthy, connection, tenant_id) do
    emit_health_transition_telemetry(:unhealthy, connection, tenant_id)

    Backfill.Notifications.notify!(tenant_id, %{
      type: :connection_unhealthy,
      title: "Connection unhealthy: #{connection.label || connection.connector}",
      body:
        "#{connection.label || connection.connector} has become unhealthy after repeated failures",
      severity: :critical,
      link: "/connectors",
      metadata: %{
        connection_id: connection.id,
        connection_name: connection.label || connection.connector
      }
    })
  rescue
    e -> Logger.warning("Failed to send health notification: #{inspect(e)}")
  end

  defp maybe_notify_health_change(old_status, :healthy, connection, tenant_id)
       when old_status in [:degraded, :unhealthy, :setup_failed] do
    Backfill.Notifications.notify!(tenant_id, %{
      type: :connection_restored,
      title: "Connection restored: #{connection.label || connection.connector}",
      body: "#{connection.label || connection.connector} is syncing successfully again.",
      severity: :info,
      link: "/connectors",
      metadata: %{
        connection_id: connection.id,
        connection_name: connection.label || connection.connector,
        old_status: to_string(old_status),
        send_email: old_status == :unhealthy
      }
    })
  rescue
    e -> Logger.warning("Failed to send restoration notification: #{inspect(e)}")
  end

  defp maybe_notify_health_change(_old_status, _new_status, _connection, _tenant_id), do: :ok

  defp emit_health_transition_telemetry(status, connection, tenant_id) do
    :telemetry.execute(
      [:backfill, :connection_health, :transition],
      %{count: 1},
      %{
        tenant_id: tenant_id,
        connection_id: connection.id,
        connection_name: connection.label || connection.connector,
        connector: connection.connector,
        status: status,
        consecutive_failures: connection.consecutive_failures,
        last_error_class: connection.last_error_class
      }
    )
  end

  defp truncate_error(nil), do: nil

  defp truncate_error(error) when is_binary(error) do
    String.slice(error, 0, 500)
  end

  defp truncate_error(error), do: inspect(error) |> String.slice(0, 500)
end
