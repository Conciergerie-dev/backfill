# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.UnreturnedWriterReactor do
  @moduledoc false

  use Reactor

  alias Backfill.Provenance.ResourceWriterStep
  alias Backfill.Testing.Provenance.UnreturnedWriterSpec

  input(:tenant)
  input(:canonical)
  input(:payload_map)

  step :persist,
       {ResourceWriterStep, spec: UnreturnedWriterSpec} do
    argument(:tenant, input(:tenant))
    argument(:canonical, input(:canonical))
    argument(:payload_map, input(:payload_map))
  end

  step :finish do
    argument(:effect, result(:persist))
    run(fn %{effect: effect}, _ctx -> {:ok, effect} end)
  end

  return(:finish)

  @doc false
  def __resource_writer_step__, do: UnreturnedWriterSpec.reactor_entrypoint()
end
