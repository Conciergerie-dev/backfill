# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.SentryTracesSampler do
  @moduledoc """
  Custom traces sampler for Sentry. Controls the sampling rate based on
  the type of operation. Returns a float between 0.0 and 1.0.

  Used in production via `traces_sampler` config in runtime.exs.
  In dev, `traces_sample_rate: 1.0` applies instead (all traces captured).
  """

  @spec sample(map()) :: float()
  def sample(%{transaction_context: %{name: name}} = context) do
    cond do
      health_check?(name) -> 0.0
      context[:parent_sampled] == true -> 1.0
      http_server?(context) -> 0.01
      oban_job?(context) -> 0.05
      true -> 0.01
    end
  end

  def sample(_), do: 0.01

  defp health_check?(name) when is_binary(name) do
    name in ["GET /health", "GET /ready"]
  end

  defp health_check?(_), do: false

  defp http_server?(%{transaction_context: %{op: "http.server"}}), do: true
  defp http_server?(_), do: false

  defp oban_job?(%{transaction_context: %{op: "queue.process"}}), do: true
  defp oban_job?(_), do: false
end
