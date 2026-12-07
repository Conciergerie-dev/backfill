# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorRateLimitBudget do
  @moduledoc """
  Host-owned provider and connection rate-limit budget primitive for connectors.
  """

  alias Backfill.Repo

  @table "connector_rate_limit_buckets"
  @provider_limit_count 100
  @connection_limit_count 10
  @interval_ms 1_000

  def default_policy do
    %{
      "provider" => %{"limit" => @provider_limit_count, "intervalMs" => @interval_ms},
      "connection" => %{"limit" => @connection_limit_count, "intervalMs" => @interval_ms}
    }
  end

  def manifest_policy(%{manifest: %{"rateLimitPolicy" => policy}}) when is_map(policy),
    do: policy

  def manifest_policy(_extension), do: default_policy()

  def check_http_budget!(nil, _opts), do: :ok

  def check_http_budget!(%{connection: connection} = connector_runtime, opts) do
    cost = request_cost(opts)
    provider = connection.provider
    policy = rate_limit_policy(connector_runtime)

    budgets = [
      budget(:provider, provider, provider, policy["provider"], cost),
      budget(:connection, connection.id, provider, policy["connection"], cost,
        connector_key: connection.connector_key,
        connection_id: connection.connection_id
      )
    ]

    case consume(budgets) do
      {:ok, _budgets} ->
        :ok

      {:error, budget} ->
        raise "Rate limit budget exceeded for #{budget.scope} #{budget.scope_key}; retry after #{budget.retry_after_ms}ms"
    end
  end

  def check_http_budget!(_runtime, _opts), do: :ok

  def consume(budgets) when is_list(budgets) do
    now = NaiveDateTime.utc_now()

    Repo.transaction(fn ->
      budgets = Enum.sort_by(budgets, &{&1.scope, &1.scope_key})

      states =
        Enum.map(budgets, fn budget ->
          ensure_bucket(budget, now)
          budget |> lock_bucket() |> bucket_state(budget, now)
        end)

      case Enum.find(states, &(&1.available < &1.cost)) do
        nil ->
          Enum.each(states, &consume_budget(&1, now))
          {:ok, Enum.map(states, &budget_response/1)}

        blocked ->
          touch_budget(blocked, now)
          {:error, rate_limited_response(blocked, now)}
      end
    end)
    |> case do
      {:ok, result} -> result
      {:error, reason} -> {:error, reason}
    end
  end

  def budget(scope, scope_key, provider, policy, cost \\ 1, metadata \\ []) do
    %{
      scope: Atom.to_string(scope),
      scope_key: to_string(scope_key),
      provider: provider,
      limit_count: positive_integer(policy["limit"] || policy[:limit], 1),
      interval_ms:
        positive_integer(policy["intervalMs"] || policy["interval_ms"] || policy[:interval_ms], 1),
      cost: cost,
      metadata: Map.new(metadata)
    }
  end

  defp request_cost(%{"rateLimit" => %{"cost" => cost}}), do: positive_integer(cost, 1)
  defp request_cost(%{"rate_limit" => %{"cost" => cost}}), do: positive_integer(cost, 1)
  defp request_cost(_opts), do: 1

  defp rate_limit_policy(%{rate_limit_policy: %{} = policy}), do: normalize_policy(policy)
  defp rate_limit_policy(%{"rateLimitPolicy" => %{} = policy}), do: normalize_policy(policy)
  defp rate_limit_policy(%{"rate_limit_policy" => %{} = policy}), do: normalize_policy(policy)
  defp rate_limit_policy(_runtime), do: default_policy()

  defp normalize_policy(policy) do
    default = default_policy()

    %{
      "provider" =>
        Map.get(policy, "provider") || Map.get(policy, :provider) || default["provider"],
      "connection" =>
        Map.get(policy, "connection") || Map.get(policy, :connection) || default["connection"]
    }
  end

  defp ensure_bucket(budget, now) do
    reset_at = NaiveDateTime.add(now, budget.interval_ms, :millisecond)

    Repo.query!(
      """
      INSERT INTO #{@table}
        (id, scope, scope_key, provider, limit_count, interval_ms, available,
         reset_at, last_checked_at, metadata, inserted_at, updated_at)
      VALUES ($1, $2, $3, $4, $5, $6, $5, $7, $8, $9, $8, $8)
      ON CONFLICT (scope, scope_key) DO UPDATE SET
        provider = EXCLUDED.provider,
        limit_count = EXCLUDED.limit_count,
        interval_ms = EXCLUDED.interval_ms,
        metadata = #{@table}.metadata || EXCLUDED.metadata,
        updated_at = EXCLUDED.updated_at
      """,
      [
        Ecto.UUID.bingenerate(),
        budget.scope,
        budget.scope_key,
        budget.provider,
        budget.limit_count,
        budget.interval_ms,
        reset_at,
        now,
        budget.metadata
      ]
    )
  end

  defp lock_bucket(budget) do
    %Postgrex.Result{columns: columns, rows: [row]} =
      Repo.query!(
        """
        SELECT scope, scope_key, provider, limit_count, interval_ms, available, reset_at
        FROM #{@table}
        WHERE scope = $1 AND scope_key = $2
        FOR UPDATE
        """,
        [budget.scope, budget.scope_key]
      )

    columns
    |> Enum.zip(row)
    |> Map.new()
  end

  defp bucket_state(row, budget, now) do
    reset_at = row["reset_at"]

    {available, reset_at} =
      if NaiveDateTime.compare(reset_at, now) != :gt do
        {budget.limit_count, NaiveDateTime.add(now, budget.interval_ms, :millisecond)}
      else
        {min(row["available"], budget.limit_count), reset_at}
      end

    Map.merge(budget, %{
      available: available,
      reset_at: reset_at,
      limit_count: budget.limit_count,
      interval_ms: budget.interval_ms
    })
  end

  defp consume_budget(state, now) do
    Repo.query!(
      """
      UPDATE #{@table}
      SET available = $3,
          reset_at = $4,
          last_checked_at = $5,
          updated_at = $5
      WHERE scope = $1 AND scope_key = $2
      """,
      [state.scope, state.scope_key, state.available - state.cost, state.reset_at, now]
    )
  end

  defp touch_budget(state, now) do
    Repo.query!(
      """
      UPDATE #{@table}
      SET last_checked_at = $3,
          updated_at = $3
      WHERE scope = $1 AND scope_key = $2
      """,
      [state.scope, state.scope_key, now]
    )
  end

  defp budget_response(state) do
    %{
      "scope" => state.scope,
      "scopeKey" => state.scope_key,
      "provider" => state.provider,
      "limit" => state.limit_count,
      "intervalMs" => state.interval_ms,
      "available" => state.available - state.cost,
      "resetAt" => state.reset_at |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()
    }
  end

  defp rate_limited_response(state, now) do
    %{
      scope: state.scope,
      scope_key: state.scope_key,
      provider: state.provider,
      limit: state.limit_count,
      interval_ms: state.interval_ms,
      available: state.available,
      retry_after_ms: max(NaiveDateTime.diff(state.reset_at, now, :millisecond), 0)
    }
  end

  defp positive_integer(value, _default) when is_integer(value) and value > 0, do: value

  defp positive_integer(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} when parsed > 0 -> parsed
      _parse_error -> default
    end
  end

  defp positive_integer(_value, default), do: default
end
