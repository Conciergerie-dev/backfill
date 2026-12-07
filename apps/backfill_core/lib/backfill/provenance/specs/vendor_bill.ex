# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Specs.VendorBill do
  @moduledoc "Registered shared-writer binding for ordinary canonical VendorBills."

  alias Backfill.Inbound.Finance.VendorBillReactor
  alias Backfill.Provenance.Adapters.VendorBill, as: VendorBillAdapter
  alias Backfill.Provenance.Codecs.VendorBill, as: VendorBillCodec
  alias Backfill.Provenance.{ResourceWriter, ResourceWriterStep}
  alias Backfill.Resources.Finance.VendorBill

  @behaviour Backfill.Provenance.ResourceSpec

  @impl true
  def resource_id, do: :vendor_bill

  @impl true
  def resource, do: VendorBill

  @impl true
  def reactor, do: VendorBillReactor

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
  def document_type, do: "finance.vendor_bill"

  @impl true
  def event_scope, do: "vendor_bill"

  @impl true
  def actor_actions,
    do: [:create, :update, :post, :submit, :approve, :reject, :void, :delete]

  @impl true
  def codec, do: VendorBillCodec

  @impl true
  def adapter, do: VendorBillAdapter

  @impl true
  def writer, do: ResourceWriter
end
