# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.VendorCreditAcceptedCommand do
  @moduledoc """
  Read-only authentication for an already accepted VendorCredit actor command.

  This lookup lets an HTTP path miss distinguish a new target from changed-target
  reuse without executing the VendorCredit workflow or shared writer.
  """
  alias Backfill.Provenance.{MutationContext, ResourcePropagation}
  alias Backfill.Provenance.Specs.VendorCredit, as: VendorCreditSpec
  alias Backfill.Resources.{CanonicalMutation, LedgerMutationGroup}

  def update_target(tenant, actor, provenance) when is_list(provenance) do
    with {:ok, :update} <- Keyword.fetch(provenance, :action),
         {:ok, surface} <- Keyword.fetch(provenance, :surface),
         {:ok, command_key} <- Keyword.fetch(provenance, :idempotency_key),
         {:ok, mutation_context} <-
           ResourcePropagation.actor_context(
             :vendor_credit,
             actor,
             surface,
             :update,
             command_key,
             provenance
           ) do
      authenticate_update_target(tenant.id, mutation_context, command_key)
    else
      :error -> {:error, :vendor_credit_actor_provenance_required}
      {:ok, _other_action} -> {:error, :vendor_credit_action_identity_mismatch}
      {:error, _reason} = error -> error
    end
  end

  defp authenticate_update_target(tenant_id, mutation_context, command_key) do
    case ResourcePropagation.accepted_actor_mutation(
           VendorCreditSpec,
           tenant_id,
           mutation_context,
           command_key
         ) do
      nil ->
        {:ok, nil}

      {%LedgerMutationGroup{} = group, %CanonicalMutation{} = mutation} ->
        with :ok <- validate_actor_group(group, mutation_context) do
          {:ok, mutation.document_id}
        end
    end
  end

  def validate_actor_group(group, mutation_context) do
    attrs = MutationContext.to_group_attributes(mutation_context)

    if group.request_digest == attrs.request_digest and
         group.correlation_id == mutation_context.correlation_id,
       do: :ok,
       else: {:error, :group_idempotency_conflict}
  end
end
