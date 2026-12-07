# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Testing.Provenance.ContractSpec do
  @moduledoc false

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :provenance_contract_fixture

  @impl true
  def resource, do: Backfill.Resources.Finance.Expense

  @impl true
  def reactor, do: Backfill.Testing.Provenance.ContractReactor

  @impl true
  def reactor_entrypoint,
    do: %{
      step: :persist,
      module: Backfill.Provenance.ResourceWriterStep,
      function: :dispatch,
      arguments: %{
        tenant: {:input, :tenant},
        canonical: {:input, :canonical},
        payload_map: {:input, :payload_map}
      }
    }

  @impl true
  def document_type, do: "test.provenance_resource"

  @impl true
  def event_scope, do: "provenance-contract"

  @impl true
  def actor_actions, do: [:create, :update, :submit, :approve, :reject, :void, :delete]

  @impl true
  def codec, do: Backfill.Testing.Provenance.ContractCodec

  @impl true
  def adapter, do: Backfill.Testing.Provenance.ContractAdapter

  @impl true
  def writer, do: Backfill.Provenance.ResourceWriter
end
