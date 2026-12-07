# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.RateLimit.Counters do
  @moduledoc false
  use GenServer

  @tables %{
    auth: :rate_limit_counters,
    api_pre_auth: :api_ip_counters,
    api_client: :api_client_counters
  }
  @sweep_ms 1_000

  def table(pool), do: Map.fetch!(@tables, pool)

  def child_specs do
    Enum.map(@tables, fn {_pool, table} ->
      Supervisor.child_spec({__MODULE__, table}, id: table)
    end)
  end

  def start_link(table), do: GenServer.start_link(__MODULE__, table, name: table)

  def admit(table, key, expires_at, cap) do
    GenServer.call(table, {:admit, key, expires_at, cap})
  catch
    :exit, {_reason, {GenServer, :call, _args}} -> :unavailable
  end

  @impl true
  def init(table) do
    :ets.new(table, [:set, :named_table, :public, write_concurrency: true])
    Process.send_after(self(), :sweep, @sweep_ms)
    {:ok, %{table: table, expirations: MapSet.new()}}
  end

  @impl true
  def handle_call({:admit, key, expires_at, cap}, _from, %{table: table} = state) do
    # Only this owner inserts rows. Warm counters increment directly in ETS.
    now = System.monotonic_time(:millisecond)
    state = if :ets.info(table, :size) >= cap, do: sweep(state, now), else: state

    cond do
      expires_at <= now ->
        {:reply, :expired, state}

      :ets.member(table, key) ->
        {:reply, :ets.update_counter(table, key, {2, 1}), state}

      :ets.info(table, :size) < cap ->
        :ets.insert(table, {key, 1, expires_at})
        {:reply, 1, %{state | expirations: MapSet.put(state.expirations, expires_at)}}

      true ->
        {:reply, :full, state}
    end
  end

  @impl true
  def handle_info(:sweep, state) do
    state = sweep(state, System.monotonic_time(:millisecond))
    Process.send_after(self(), :sweep, @sweep_ms)
    {:noreply, state}
  end

  # Track one deadline per fixed window so a full, live table costs no scan.
  defp sweep(state, now) do
    if Enum.any?(state.expirations, &(&1 <= now)) do
      :ets.select_delete(state.table, [{{:_, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}])
      %{state | expirations: MapSet.reject(state.expirations, &(&1 <= now))}
    else
      state
    end
  end
end
