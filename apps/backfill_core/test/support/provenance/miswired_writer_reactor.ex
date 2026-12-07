# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.MiswiredWriterReactor do
  @moduledoc false

  use Reactor

  alias Backfill.Provenance.ResourceWriterStep
  alias Backfill.Testing.Provenance.MiswiredWriterSpec

  input(:tenant)
  input(:canonical)
  input(:payload_map)

  step :persist,
       {ResourceWriterStep, spec: MiswiredWriterSpec} do
    argument :tenant, input(:tenant) do
      transform(&Function.identity/1)
    end

    argument(:canonical, input(:payload_map))
    argument(:payload_map, input(:canonical))
  end

  @doc false
  def __resource_writer_step__, do: MiswiredWriterSpec.reactor_entrypoint()
end
