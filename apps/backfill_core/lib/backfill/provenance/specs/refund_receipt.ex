# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.RefundReceipt do
  @moduledoc "Registered shared-writer binding for canonical RefundReceipts."

  alias Backfill.Inbound.Finance.RefundReceiptReactor
  alias Backfill.Provenance.Adapters.RefundReceipt, as: RefundReceiptAdapter
  alias Backfill.Provenance.Codecs.RefundReceipt, as: RefundReceiptCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.RefundReceipt

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :refund_receipt

  @impl true
  def resource, do: RefundReceipt

  @impl true
  def reactor, do: RefundReceiptReactor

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
  def document_type, do: "finance.refund_receipt"

  @impl true
  def event_scope, do: "refund_receipt"

  @impl true
  def actor_actions,
    do: [:create, :update] ++ RefundReceiptCodec.semantic_actions()

  @impl true
  def codec, do: RefundReceiptCodec

  @impl true
  def adapter, do: RefundReceiptAdapter

  @impl true
  def writer, do: ResourceWriter
end
