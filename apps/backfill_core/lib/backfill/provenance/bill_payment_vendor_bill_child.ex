# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.BillPaymentVendorBillChild do
  @moduledoc """
  Authenticates one reciprocal VendorBill balance child caused by a BillPayment root.

  The authority is built by the root companion and binds the tenant, mutation group,
  BillPayment mutation, VendorBill document, and exact VendorBill locator. The child
  writer independently verifies those links before it may accept payment evidence.
  """

  import Ecto.Query

  alias Backfill.Provenance.{
    Digest,
    MutationContext,
    ResourceAtomicCompanion
  }

  alias Backfill.Provenance.Codecs.VendorBill, as: VendorBillCodec
  alias Backfill.Provenance.Specs.VendorBill, as: VendorBillSpec
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalMutation
  alias Backfill.Resources.Finance.VendorBill

  @behaviour ResourceAtomicCompanion

  @schema_version 1
  @root_document_types ["finance.bill_payment", "bill_payment"]

  @enforce_keys [
    :tenant_id,
    :group_kind,
    :vendor_bill_id,
    :root_mutation_id,
    :source_evidence
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant_id: Ecto.UUID.t(),
          group_kind: atom(),
          vendor_bill_id: Ecto.UUID.t(),
          root_mutation_id: Ecto.UUID.t(),
          source_evidence: map()
        }

  @doc "Builds server-owned authority for one exact VendorBill balance child."
  @spec new(MutationContext.t(), map(), Ecto.UUID.t(), Ecto.UUID.t()) :: t()
  def new(
        %MutationContext{} = context,
        payload,
        vendor_bill_id,
        root_mutation_id
      )
      when is_map(payload) and is_binary(vendor_bill_id) and is_binary(root_mutation_id) do
    target_locator =
      payload
      |> VendorBillCodec.normalize_payload()
      |> VendorBillCodec.target_locator!()

    state = %{
      "root_mutation_id" => root_mutation_id,
      "target_locator" => target_locator,
      "tenant_id" => context.tenant_id,
      "vendor_bill_id" => vendor_bill_id
    }

    %__MODULE__{
      tenant_id: context.tenant_id,
      group_kind: context.group_kind,
      vendor_bill_id: vendor_bill_id,
      root_mutation_id: root_mutation_id,
      source_evidence: %{
        "digest" => Digest.component("vendor-bill-payment-authority", state),
        "kind" => "vendor_bill_payment_authority",
        "schema_version" => @schema_version,
        "state" => state
      }
    }
  end

  @impl ResourceAtomicCompanion
  def source_evidence(%__MODULE__{source_evidence: source_evidence}), do: source_evidence

  @impl ResourceAtomicCompanion
  def group_kind(%__MODULE__{group_kind: group_kind}), do: group_kind

  @impl ResourceAtomicCompanion
  def prepare_atomic(
        %__MODULE__{} = companion,
        %MutationContext{} = context,
        %{
          event: event,
          group: group,
          input_payload: payload,
          opts: opts,
          spec: VendorBillSpec,
          target_locator: target_locator
        }
      ) do
    expected = new(context, payload, companion.vendor_bill_id, companion.root_mutation_id)

    with true <- companion.tenant_id == context.tenant_id,
         true <- companion.group_kind == context.group_kind,
         true <- companion.source_evidence == expected.source_evidence,
         true <- target_locator == expected.source_evidence["state"]["target_locator"],
         true <- Keyword.get(opts, :command_action) == :update,
         true <- Keyword.get(opts, :semantic_action) == :update_payment_balance,
         true <- event.causation_mutation_id == companion.root_mutation_id,
         true <- event.root_mutation_id == companion.root_mutation_id,
         %CanonicalMutation{} = root <-
           root_mutation(context.tenant_id, group.id, companion.root_mutation_id),
         true <- root.document_type in @root_document_types,
         %VendorBill{} = vendor_bill <-
           VendorBillSpec.adapter().get_document(context.tenant_id, companion.vendor_bill_id),
         true <- VendorBillCodec.target_locator!(payload) == target_locator,
         true <- vendor_bill.id == companion.vendor_bill_id do
      {:ok, %{root: root, vendor_bill: vendor_bill}}
    else
      _invalid -> {:error, :bill_payment_vendor_bill_child_authority_invalid}
    end
  end

  def prepare_atomic(_companion, _context, _claim),
    do: {:error, :bill_payment_vendor_bill_child_invalid}

  @impl ResourceAtomicCompanion
  def complete_atomic(
        %__MODULE__{} = companion,
        %{root: root, vendor_bill: vendor_bill},
        %{document: %VendorBill{} = document, mutation: mutation} = effect
      ) do
    with true <- document.id == vendor_bill.id,
         true <- mutation.document_id == vendor_bill.id,
         true <- mutation.mutation_group_id == root.mutation_group_id,
         true <- mutation.causation_mutation_id == companion.root_mutation_id,
         true <- mutation.root_mutation_id == companion.root_mutation_id,
         true <-
           get_in(mutation.command, ["payment_evidence", "state", "root_mutation_id"]) ==
             companion.root_mutation_id do
      {:ok, effect}
    else
      _invalid -> {:error, :bill_payment_vendor_bill_child_effect_invalid}
    end
  end

  def complete_atomic(_companion, _state, _effect),
    do: {:error, :bill_payment_vendor_bill_child_invalid}

  defp root_mutation(tenant_id, group_id, mutation_id) do
    CanonicalMutation
    |> where(
      [mutation],
      mutation.tenant_id == ^tenant_id and mutation.mutation_group_id == ^group_id and
        mutation.id == ^mutation_id
    )
    |> Repo.one()
  end
end
