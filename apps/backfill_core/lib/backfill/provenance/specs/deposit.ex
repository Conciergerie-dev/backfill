# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.Deposit do
  @moduledoc "Registered shared-writer binding for ordinary canonical Deposits."

  alias Backfill.Inbound.Finance.DepositReactor
  alias Backfill.Provenance.Adapters.Deposit, as: DepositAdapter
  alias Backfill.Provenance.Codecs.Deposit, as: DepositCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.Deposit

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :deposit

  @impl true
  def resource, do: Deposit

  @impl true
  def reactor, do: DepositReactor

  @impl true
  def reactor_entrypoint,
    do: %{
      step: :persist,
      module: ResourceWriterStep,
      function: :dispatch,
      arguments: %{
        tenant: {:input, :tenant},
        canonical: {:result, :build_canonical},
        payload_map: {:result, :validate_canonical}
      }
    }

  @impl true
  def document_type, do: "finance.deposit"

  @impl true
  def event_scope, do: "deposit"

  @impl true
  def actor_actions, do: [:create, :update] ++ DepositCodec.semantic_actions()

  @impl true
  def codec, do: DepositCodec

  @impl true
  def adapter, do: DepositAdapter

  @impl true
  def writer, do: ResourceWriter
end
