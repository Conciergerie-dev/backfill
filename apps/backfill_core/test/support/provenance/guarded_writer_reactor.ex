# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.GuardedWriterReactor do
  @moduledoc false

  use Reactor

  alias Backfill.Provenance.ResourceWriterStep
  alias Backfill.Testing.Provenance.GuardedWriterSpec

  input(:tenant)
  input(:canonical)
  input(:payload_map)

  step :persist,
       {ResourceWriterStep, spec: GuardedWriterSpec} do
    argument(:tenant, input(:tenant))
    argument(:canonical, input(:canonical))
    argument(:payload_map, input(:payload_map))
    guard(fn _args, _ctx -> :cont end)
  end

  @doc false
  def __resource_writer_step__, do: GuardedWriterSpec.reactor_entrypoint()
end
