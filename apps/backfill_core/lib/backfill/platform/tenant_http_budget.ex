# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.TenantHttpBudget do
  @moduledoc """
  Tenant-wide outbound HTTP request budget for extension executions.

  Each execution still has its own per-second counter. This process adds the
  cross-execution tenant budget so concurrent scripts cannot multiply egress
  throughput beyond the configured tenant cap.
  """

  use GenServer

  @default_requests_per_second 10

  def start_link(_opts) do
    GenServer.start_link(__MODULE__, %{}, name: __MODULE__)
  end

  @impl true
  def init(state), do: {:ok, state}

  @spec check!(String.t() | nil) :: :ok
  def check!(nil), do: :ok

  def check!(tenant_id) when is_binary(tenant_id) do
    case GenServer.call(__MODULE__, {:check, tenant_id, System.monotonic_time(:millisecond)}) do
      :ok ->
        :ok

      {:error, max} ->
        raise "Tenant HTTP rate limit exceeded: maximum #{max} requests per second"
    end
  end

  @doc false
  def reset do
    GenServer.call(__MODULE__, :reset)
  end

  @impl true
  def handle_call({:check, tenant_id, now}, _from, state) do
    max = requests_per_second()
    state = prune_stale_windows(state, now)
    {window_start, count} = Map.get(state, tenant_id, {now, 0})

    if now - window_start >= 1_000 do
      {:reply, :ok, Map.put(state, tenant_id, {now, 1})}
    else
      check_current_window(state, tenant_id, window_start, count, max)
    end
  end

  def handle_call(:reset, _from, _state), do: {:reply, :ok, %{}}

  defp check_current_window(state, tenant_id, window_start, count, max) do
    if count >= max do
      {:reply, {:error, max}, state}
    else
      {:reply, :ok, Map.put(state, tenant_id, {window_start, count + 1})}
    end
  end

  defp prune_stale_windows(state, now) do
    Map.reject(state, fn {_tenant_id, {window_start, _count}} -> now - window_start >= 1_000 end)
  end

  defp requests_per_second do
    :backfill_core
    |> Application.get_env(Backfill.Platform, [])
    |> Keyword.get(:http_requests_per_tenant_per_second, @default_requests_per_second)
  end
end
