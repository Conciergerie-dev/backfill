# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.CreditMemo do
  @moduledoc "Registered shared-writer binding for canonical CreditMemos."

  alias Backfill.Inbound.Finance.CreditMemoReactor
  alias Backfill.Provenance.Adapters.CreditMemo, as: CreditMemoAdapter
  alias Backfill.Provenance.Codecs.CreditMemo, as: CreditMemoCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.CreditMemo

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :credit_memo

  @impl true
  def resource, do: CreditMemo

  @impl true
  def reactor, do: CreditMemoReactor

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
  def document_type, do: "finance.credit_memo"

  @impl true
  def event_scope, do: "credit_memo"

  @impl true
  def actor_actions,
    do:
      [
        :apply,
        :bulk_void,
        :create,
        :post,
        :unapply,
        :update
      ] ++ CreditMemoCodec.semantic_actions()

  @impl true
  def codec, do: CreditMemoCodec

  @impl true
  def adapter, do: CreditMemoAdapter

  @impl true
  def writer, do: ResourceWriter
end
