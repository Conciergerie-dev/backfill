# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.BillPayment do
  @moduledoc "Shared-writer binding for ordinary canonical BillPayments."

  alias Backfill.Inbound.Finance.BillPaymentReactor
  alias Backfill.Provenance.Adapters.BillPayment, as: BillPaymentAdapter
  alias Backfill.Provenance.Codecs.BillPayment, as: BillPaymentCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.BillPayment

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :bill_payment

  @impl true
  def resource, do: BillPayment

  @impl true
  def reactor, do: BillPaymentReactor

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
  def document_type, do: "finance.bill_payment"

  @impl true
  def event_scope, do: "bill_payment"

  @impl true
  def actor_actions, do: [:create, :update, :void, :delete]

  @impl true
  def codec, do: BillPaymentCodec

  @impl true
  def adapter, do: BillPaymentAdapter

  @impl true
  def writer, do: ResourceWriter
end
