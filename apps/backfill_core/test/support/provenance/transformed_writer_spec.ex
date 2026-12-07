# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.TransformedWriterSpec do
  @moduledoc false

  alias Backfill.Testing.Provenance.ContractSpec

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :transformed_writer_fixture

  @impl true
  defdelegate resource(), to: ContractSpec

  @impl true
  def reactor, do: Backfill.Testing.Provenance.TransformedWriterReactor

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
