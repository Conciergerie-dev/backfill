# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: Apache-2.0

defmodule Backfill.Connectors.Context do
  @moduledoc """
  Host-created execution identity and bounded provider access.

  `connection_id` is the stable public connection identity. `deadline` is a
  monotonic millisecond deadline. The HTTP function binds credentials and origin
  restrictions; callbacks must not serialize this context or return secrets.
  No Ash records, persistence handles or job arguments form part of this API.
  HTTP response JSON retains integers and represents fractional numbers as exact
  decimal strings, including nested provider metadata. Connectors must not turn
  monetary values into floats.
  Query params accept scalar strings/numbers/booleans or lists of those values.
  Lists become repeated query keys; nil and empty lists omit the key.
  """

  alias Backfill.Connectors.Error

  @enforce_keys [:tenant_id, :connection_id, :run_id, :settings, :deadline, :http]
  @derive {Inspect, except: [:http]}
  defstruct [:tenant_id, :connection_id, :run_id, :settings, :deadline, :http]

  @type request :: %{
          required(:url) => String.t(),
          optional(:method) => :get | :post,
          optional(:params) => map(),
          optional(:json) => term(),
          optional(:headers) => [{String.t(), String.t()}]
        }
  @type response :: %{status: pos_integer(), headers: map(), body: term()}
  @type t :: %__MODULE__{
          tenant_id: String.t(),
          connection_id: String.t(),
          run_id: String.t(),
          settings: map(),
          deadline: integer(),
          http: (request() -> {:ok, response()} | {:error, Error.t()})
        }

  @spec request(t(), request()) :: {:ok, response()} | {:error, Error.t()}
  def request(%__MODULE__{http: http}, request), do: http.(request)
end
