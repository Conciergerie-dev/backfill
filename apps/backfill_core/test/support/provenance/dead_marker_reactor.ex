# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.DeadMarkerReactor do
  @moduledoc false

  use Reactor

  alias Backfill.Testing.Provenance.ContractSpec

  input(:tenant)
  input(:canonical)
  input(:payload_map)

  step :persist do
    argument(:tenant, input(:tenant))
    argument(:canonical, input(:canonical))
    argument(:payload_map, input(:payload_map))
    run(fn _args, _ctx -> {:ok, :legacy_only} end)
  end

  @doc false
  def __resource_writer_step__, do: ContractSpec.reactor_entrypoint()
end
