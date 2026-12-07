# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Plugs.SanitizeLogging do
  @moduledoc """
  Adds sanitized request metadata so logs never expose sensitive headers.
  """

  require Logger

  @behaviour Plug

  # Standard headers that should always be redacted
  @sensitive_headers ~w(authorization stripe-signature)

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    redacted =
      conn.req_headers
      |> Enum.filter(fn {key, _} -> key in @sensitive_headers end)
      |> Enum.into(%{}, fn {key, _value} -> {key, "[REDACTED]"} end)

    Logger.metadata(redacted_headers: redacted)

    conn
  end
end
