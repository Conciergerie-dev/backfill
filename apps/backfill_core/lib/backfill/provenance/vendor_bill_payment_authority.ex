# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.VendorBillPaymentAuthority do
  @moduledoc """
  Server-owned authority for one causally linked VendorBill settlement child.

  A settlement host constructs this companion from the already-persisted root
  mutation. The shared writer then authenticates the exact parent/root links,
  target locator, semantic action, and resulting payment evidence. No payload
  field or event chronology can establish that causation.
  """

  alias Backfill.Provenance.{
    Digest,
    MutationContext,
    ResourceAtomicCompanion
  }

  alias Backfill.Provenance.Codecs.VendorBill, as: VendorBillCodec
  alias Backfill.Provenance.Specs.VendorBill, as: VendorBillSpec
  alias Backfill.Resources.CanonicalMutation

  @behaviour ResourceAtomicCompanion
  @schema_version 1

  @enforce_keys [
    :tenant_id,
    :group_kind,
    :root_mutation_id,
    :root_document_id,
    :root_document_type,
    :target_document_id,
    :target_locator,
    :source_evidence
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          tenant_id: Ecto.UUID.t(),
          group_kind: atom(),
          root_mutation_id: Ecto.UUID.t(),
          root_document_id: Ecto.UUID.t(),
          root_document_type: String.t(),
          target_document_id: Ecto.UUID.t(),
          target_locator: map(),
          source_evidence: map()
        }

  @doc "Constructs the narrow shared-writer authority for a VendorBill balance child."
  @spec new(
          MutationContext.t(),
          CanonicalMutation.t(),
          Ecto.UUID.t(),
          map(),
          Ecto.UUID.t()
        ) :: t()
  def new(
        %MutationContext{} = context,
        %CanonicalMutation{} = root_mutation,
        target_document_id,
        target_locator,
        application_id
      ) do
    state = %{
      "application_id" => application_id,
      "source_document_id" => root_mutation.document_id,
      "source_document_type" => root_mutation.document_type,
      "target_locator" => target_locator
    }

    %__MODULE__{
      tenant_id: context.tenant_id,
      group_kind: context.group_kind,
      root_mutation_id: root_mutation.id,
      root_document_id: root_mutation.document_id,
      root_document_type: root_mutation.document_type,
      target_document_id: target_document_id,
      target_locator: target_locator,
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
          input_payload: payload,
          opts: opts,
          spec: VendorBillSpec,
          target_locator: target_locator
        }
      ) do
    validations = [
      {companion.tenant_id == context.tenant_id, :tenant_mismatch},
      {companion.group_kind == context.group_kind, :vendor_bill_payment_group_kind_mismatch},
      {companion.target_locator == target_locator, :vendor_bill_payment_target_locator_mismatch},
      {companion.target_locator == VendorBillCodec.target_locator!(payload),
       :vendor_bill_payment_payload_locator_mismatch},
      {event.causation_mutation_id == companion.root_mutation_id,
       :vendor_bill_payment_causation_mismatch},
      {event.root_mutation_id == companion.root_mutation_id, :vendor_bill_payment_root_mismatch},
      {Keyword.get(opts, :command_action) == :update_payment_balance,
       :vendor_bill_payment_command_action_mismatch},
      {Keyword.get(opts, :semantic_action) == :update_payment_balance,
       :vendor_bill_payment_semantic_action_mismatch}
    ]

    case Enum.find(validations, fn {valid?, _reason} -> not valid? end) do
      nil -> {:ok, companion}
      {_valid?, reason} -> {:error, reason}
    end
  rescue
    ArgumentError -> {:error, :vendor_bill_payment_payload_locator_mismatch}
  end

  def prepare_atomic(_companion, _context, _claim),
    do: {:error, :vendor_bill_payment_authority_invalid}

  @impl ResourceAtomicCompanion
  def complete_atomic(
        %__MODULE__{} = companion,
        %__MODULE__{},
        %{mutation: %CanonicalMutation{} = child_mutation} = effect
      ) do
    payment_state = get_in(child_mutation.command, ["payment_evidence", "state"])

    validations = [
      {child_mutation.tenant_id == companion.tenant_id, :tenant_mismatch},
      {child_mutation.document_id == companion.target_document_id,
       :vendor_bill_payment_target_mismatch},
      {child_mutation.causation_mutation_id == companion.root_mutation_id,
       :vendor_bill_payment_causation_mismatch},
      {child_mutation.root_mutation_id == companion.root_mutation_id,
       :vendor_bill_payment_root_mismatch},
      {child_mutation.document_type == VendorBillSpec.document_type(),
       :vendor_bill_payment_document_type_mismatch},
      {is_map(payment_state), :vendor_bill_payment_evidence_missing},
      {is_map(payment_state) &&
         payment_state["source_document_id"] == companion.root_document_id,
       :vendor_bill_payment_source_document_mismatch},
      {is_map(payment_state) &&
         payment_state["source_document_type"] == companion.root_document_type,
       :vendor_bill_payment_source_type_mismatch},
      {is_map(payment_state) && payment_state["target_locator"] == companion.target_locator,
       :vendor_bill_payment_evidence_locator_mismatch}
    ]

    case Enum.find(validations, fn {valid?, _reason} -> not valid? end) do
      nil -> {:ok, effect}
      {_valid?, reason} -> {:error, reason}
    end
  end

  def complete_atomic(_companion, _state, _effect),
    do: {:error, :vendor_bill_payment_authority_invalid}
end
