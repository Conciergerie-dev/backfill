# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.LogFormatter do
  @moduledoc """
  Provider-neutral JSON logs with request connections excluded from metadata.
  Request messages already include method, path, status, and latency.
  """

  alias LoggerJSON.Formatters.Basic

  def new(opts) do
    {_formatter, config} = Basic.new(opts)
    {__MODULE__, config}
  end

  def format(%{meta: meta} = event, config) do
    Basic.format(
      %{event | meta: Map.delete(meta, :conn)},
      config
    )
  end
end
