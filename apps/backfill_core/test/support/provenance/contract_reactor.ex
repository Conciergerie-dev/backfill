# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.ContractReactor do
  @moduledoc false

  use Reactor

  alias Backfill.Provenance.{ResourceReactor, ResourceWriterStep}
  alias Backfill.Testing.Provenance.ContractSpec

  @behaviour ResourceReactor

  input(:tenant)
  input(:canonical)
  input(:payload_map)

  step :persist,
       {ResourceWriterStep, spec: ContractSpec} do
    argument(:tenant, input(:tenant))
    argument(:canonical, input(:canonical))
    argument(:payload_map, input(:payload_map))
  end

  @doc false
  @impl ResourceReactor
  def __resource_writer_step__, do: ContractSpec.reactor_entrypoint()

  @impl ResourceReactor
  def persist_legacy(_args, _ctx),
    do: {:error, {:persistence_failed, :contract_legacy_persistence_unsupported}}
end
