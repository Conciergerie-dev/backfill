# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.Payment do
  @moduledoc "Registered shared-writer binding for canonical Payments."

  alias Backfill.Inbound.Finance.PaymentReactor
  alias Backfill.Provenance.Adapters.Payment, as: PaymentAdapter
  alias Backfill.Provenance.Codecs.Payment, as: PaymentCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.Payment

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :payment

  @impl true
  def resource, do: Payment

  @impl true
  def reactor, do: PaymentReactor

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
  def document_type, do: "finance.payment"

  @impl true
  def event_scope, do: "payment"

  @impl true
  def actor_actions,
    do:
      [
        :apply,
        :bulk_assign_deposit_account,
        :create,
        :update
      ] ++ PaymentCodec.semantic_actions()

  @impl true
  def codec, do: PaymentCodec

  @impl true
  def adapter, do: PaymentAdapter

  @impl true
  def writer, do: ResourceWriter
end
