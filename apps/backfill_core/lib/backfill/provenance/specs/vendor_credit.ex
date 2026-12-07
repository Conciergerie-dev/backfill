# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.VendorCredit do
  @moduledoc "Registered shared-writer binding for canonical VendorCredits."

  alias Backfill.Inbound.Finance.VendorCreditReactor
  alias Backfill.Provenance.Adapters.VendorCredit, as: VendorCreditAdapter
  alias Backfill.Provenance.Codecs.VendorCredit, as: VendorCreditCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.VendorCredit

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :vendor_credit

  @impl true
  def resource, do: VendorCredit

  @impl true
  def reactor, do: VendorCreditReactor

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
  def document_type, do: "finance.vendor_credit"

  @impl true
  def event_scope, do: "vendor_credit"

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
      ] ++ VendorCreditCodec.semantic_actions()

  @impl true
  def codec, do: VendorCreditCodec

  @impl true
  def adapter, do: VendorCreditAdapter

  @impl true
  def writer, do: ResourceWriter
end
