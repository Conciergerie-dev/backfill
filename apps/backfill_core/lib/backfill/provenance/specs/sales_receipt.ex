# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.SalesReceipt do
  @moduledoc "Registered shared-writer binding for ordinary canonical SalesReceipts."

  alias Backfill.Inbound.Finance.SalesReceiptReactor
  alias Backfill.Provenance.Adapters.SalesReceipt, as: SalesReceiptAdapter
  alias Backfill.Provenance.Codecs.SalesReceipt, as: SalesReceiptCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.SalesReceipt

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :sales_receipt

  @impl true
  def resource, do: SalesReceipt

  @impl true
  def reactor, do: SalesReceiptReactor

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
  def document_type, do: "finance.sales_receipt"

  @impl true
  def event_scope, do: "sales_receipt"

  @impl true
  def actor_actions,
    do: [:create, :update, :post] ++ SalesReceiptCodec.semantic_actions()

  @impl true
  def codec, do: SalesReceiptCodec

  @impl true
  def adapter, do: SalesReceiptAdapter

  @impl true
  def writer, do: ResourceWriter
end
