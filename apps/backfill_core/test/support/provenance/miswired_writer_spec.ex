# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.MiswiredWriterSpec do
  @moduledoc false

  alias Backfill.Testing.Provenance.ContractSpec

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :miswired_writer_fixture

  @impl true
  defdelegate resource(), to: ContractSpec

  @impl true
  def reactor, do: Backfill.Testing.Provenance.MiswiredWriterReactor

  @impl true
  defdelegate reactor_entrypoint(), to: ContractSpec

  @impl true
  defdelegate document_type(), to: ContractSpec

  @impl true
  defdelegate event_scope(), to: ContractSpec

  @impl true
  defdelegate actor_actions(), to: ContractSpec

  @impl true
  defdelegate codec(), to: ContractSpec

  @impl true
  defdelegate adapter(), to: ContractSpec

  @impl true
  defdelegate writer(), to: ContractSpec
end
