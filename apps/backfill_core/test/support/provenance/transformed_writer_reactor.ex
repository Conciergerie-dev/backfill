# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.TransformedWriterReactor do
  @moduledoc false

  use Reactor

  alias Backfill.Provenance.ResourceWriterStep
  alias Backfill.Testing.Provenance.TransformedWriterSpec

  input(:tenant)
  input(:canonical)
  input(:payload_map)

  step :persist,
       {ResourceWriterStep, spec: TransformedWriterSpec} do
    argument(:tenant, input(:tenant))
    argument(:canonical, input(:canonical))
    argument(:payload_map, input(:payload_map))
    transform(&Function.identity/1)
  end

  @doc false
  def __resource_writer_step__, do: TransformedWriterSpec.reactor_entrypoint()
end
