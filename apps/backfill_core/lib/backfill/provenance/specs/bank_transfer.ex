# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.BankTransfer do
  @moduledoc "Registered shared-writer binding for ordinary canonical BankTransfers."

  alias Backfill.Inbound.Finance.BankTransferReactor
  alias Backfill.Provenance.Adapters.BankTransfer, as: BankTransferAdapter
  alias Backfill.Provenance.Codecs.BankTransfer, as: BankTransferCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.BankTransfer

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :bank_transfer

  @impl true
  def resource, do: BankTransfer

  @impl true
  def reactor, do: BankTransferReactor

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
  def document_type, do: "finance.bank_transfer"

  @impl true
  def event_scope, do: "bank_transfer"

  @impl true
  def actor_actions,
    do: [:create, :update, :bulk_approve, :bulk_void] ++ BankTransferCodec.semantic_actions()

  @impl true
  def codec, do: BankTransferCodec

  @impl true
  def adapter, do: BankTransferAdapter

  @impl true
  def writer, do: ResourceWriter
end
