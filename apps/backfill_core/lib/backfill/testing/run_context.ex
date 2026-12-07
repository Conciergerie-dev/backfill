# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.RunContext do
  @moduledoc "Mutable-by-return scenario state with deterministic aliases and a frozen clock."

  alias Backfill.Testing.Scenario

  @enforce_keys [:run_id, :scenario, :clock]
  defstruct [:run_id, :scenario, :clock, :tenant, aliases: %{}, results: [], metadata: %{}]

  @type t :: %__MODULE__{
          run_id: String.t(),
          scenario: Scenario.t(),
          clock: DateTime.t(),
          tenant: struct() | nil,
          aliases: %{optional(String.t()) => term()},
          results: [map()],
          metadata: map()
        }

  @spec new(Scenario.t(), keyword()) :: t()
  def new(%Scenario{} = scenario, opts \\ []) do
    %__MODULE__{
      run_id: Keyword.get_lazy(opts, :run_id, &Ecto.UUID.generate/0),
      scenario: scenario,
      clock: scenario.clock
    }
  end

  @spec put_alias(t(), String.t(), term()) :: t()
  def put_alias(%__MODULE__{} = context, name, value) when is_binary(name) do
    %{context | aliases: Map.put(context.aliases, name, value)}
  end

  @spec fetch_alias!(t(), String.t()) :: term()
  def fetch_alias!(%__MODULE__{} = context, name) when is_binary(name) do
    Map.fetch!(context.aliases, name)
  end

  @spec append_result(t(), map()) :: t()
  def append_result(%__MODULE__{} = context, result) when is_map(result) do
    %{context | results: context.results ++ [result]}
  end
end
