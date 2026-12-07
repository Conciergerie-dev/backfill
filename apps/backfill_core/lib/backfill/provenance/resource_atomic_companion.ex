# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceAtomicCompanion do
  @moduledoc """
  Narrow composition contract for a host-owned state transition that must commit
  in the same transaction as one shared-resource-writer effect.

  Companions are server-created structs. They authenticate their own evidence and
  may only extend the transaction; they do not select a resource, group, event, or
  target inside the writer.
  """

  alias Backfill.Inbound.Finance.ReactorHelpers
  alias Backfill.Provenance.GlMutationRegistry
  alias Backfill.Provenance.MutationContext
  alias Backfill.Provenance.ResourceContract

  @registered_modules [
    Backfill.Provenance.BankTransactionMutationCompanion,
    Backfill.Provenance.BillPaymentApplication,
    Backfill.Provenance.BillPaymentVendorBillChild,
    Backfill.Provenance.CreditMemoApplication,
    Backfill.Provenance.CreditMemoSourceLink,
    Backfill.Provenance.OpeningBalanceOccurrence,
    Backfill.Provenance.PaymentApplication,
    Backfill.Provenance.PaymentLinkApplication,
    Backfill.Provenance.RefundReceiptSourceLink,
    Backfill.Provenance.RecurringInvoiceOccurrence,
    Backfill.Provenance.RecurringVendorBillOccurrence,
    Backfill.Provenance.VendorBillPaymentAuthority,
    Backfill.Provenance.VendorCreditApplication
  ]

  @callback source_evidence(struct()) :: map()
  @callback group_kind(struct()) :: atom()
  @callback prepare_atomic(struct(), MutationContext.t(), map()) ::
              {:ok, term()} | {:error, term()}
  @callback complete_atomic(struct(), term(), map()) ::
              {:ok, map()} | {:error, term()}

  @doc "Returns the exact server-owned companion module allowlist."
  @spec registered_modules() :: [module()]
  def registered_modules, do: @registered_modules

  @doc "Validates a server-owned companion against its trusted context and evidence."
  def validate(nil, nil, %MutationContext{}), do: :ok

  def validate(%{__struct__: module} = companion, source_evidence, %MutationContext{} = context)
      when is_map(source_evidence) do
    with true <- module in @registered_modules,
         true <- Code.ensure_loaded?(module),
         true <- function_exported?(module, :source_evidence, 1),
         true <- function_exported?(module, :group_kind, 1),
         true <- function_exported?(module, :prepare_atomic, 3),
         true <- function_exported?(module, :complete_atomic, 3),
         ^source_evidence <- module.source_evidence(companion),
         group_kind <- module.group_kind(companion),
         true <-
           group_kind in [:system, :ui, :api, :mcp, :webhook] and context.group_kind == group_kind do
      :ok
    else
      _invalid -> {:error, :resource_atomic_companion_invalid}
    end
  end

  def validate(_companion, _source_evidence, %MutationContext{}),
    do: {:error, :resource_atomic_companion_invalid}

  @doc "Prepares and locks companion state inside the writer transaction."
  def prepare(nil, _context, _claim), do: {:ok, nil}

  def prepare(%{__struct__: module} = companion, context, claim),
    do: module.prepare_atomic(companion, context, claim)

  @doc "Completes a prepared companion transition inside the writer transaction."
  def complete(nil, _state, effect), do: {:ok, effect}

  def complete(%{__struct__: module} = companion, state, effect),
    do: module.complete_atomic(companion, state, effect)

  @doc """
  Executes an activated child resource through its registered reactor without
  allowing a companion to choose an unregistered workflow boundary.
  """
  def write_child(spec, tenant, payload, event_type, opts)
      when is_atom(spec) and is_map(tenant) and is_map(payload) and is_binary(event_type) and
             is_list(opts) do
    with true <- GlMutationRegistry.registered_spec?(spec),
         :ok <- ResourceContract.validate_spec(spec) do
      ReactorHelpers.process_with_reactor(
        spec.reactor(),
        tenant,
        payload,
        event_type,
        opts
      )
    else
      false -> {:error, :resource_atomic_companion_child_spec_inactive}
      {:error, _reason} = error -> error
    end
  end

  def write_child(_spec, _tenant, _payload, _event_type, _opts),
    do: {:error, :resource_atomic_companion_child_spec_invalid}
end
