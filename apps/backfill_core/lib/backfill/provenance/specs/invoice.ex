# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.Invoice do
  @moduledoc "Registered shared-writer binding for canonical Invoices."

  alias Backfill.Inbound.Finance.InvoiceReactor
  alias Backfill.Provenance.Adapters.Invoice, as: InvoiceAdapter
  alias Backfill.Provenance.Codecs.Invoice, as: InvoiceCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.Invoice

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :invoice

  @impl true
  def resource, do: Invoice

  @impl true
  def reactor, do: InvoiceReactor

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
  def document_type, do: "finance.invoice"

  @impl true
  def event_scope, do: "invoice"

  @impl true
  def actor_actions,
    do:
      [:create, :update, :confirm, :post, :bulk_mark_paid, :bulk_void] ++
        InvoiceCodec.semantic_actions() ++ [:delete]

  @impl true
  def codec, do: InvoiceCodec

  @impl true
  def adapter, do: InvoiceAdapter

  @impl true
  def writer, do: ResourceWriter
end
