# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.BankTransferReactor do
  @moduledoc """
  Ash Reactor for processing inbound bank transfer data.

  Orchestrates the pipeline: payload validation → canonical transformation → persistence
  → version creation → policy execution.
  Returns document metadata including payload hash for deduplication.
  """
  use Ash.Reactor

  alias Ash
  alias Ash.Changeset
  alias Backfill.Canonical.BankTransfer, as: BankTransferStruct
  alias Backfill.Contracts.Canonical.BankTransfer, as: CanonicalBankTransferContract
  alias Backfill.Contracts.Validator, as: ContractValidator
  alias Backfill.Documents.Hash
  alias Backfill.Documents.Versioning
  alias Backfill.Inbound.Finance.ReactorHelpers
  alias Backfill.Inbound.Payloads.BankTransfer, as: BankTransferPayload

  alias Backfill.Provenance.{
    MutationContext,
    MutationEventContext,
    ResourceReactor,
    ResourceWriterStep
  }

  alias Backfill.Provenance.Specs.BankTransfer, as: BankTransferSpec
  alias Backfill.Resources.Finance.BankTransfer

  @behaviour ResourceReactor

  input(:tenant)
  input(:payload)

  step :validate_payload do
    argument(:payload, input(:payload))
    run(&validate_payload/2)
  end

  step :build_canonical do
    argument(:payload, result(:validate_payload))
    run(&build_canonical/2)
  end

  step :canonical_map do
    argument(:canonical, result(:build_canonical))
    run(&canonical_map/2)
  end

  step :validate_canonical do
    argument(:canonical_map, result(:canonical_map))
    run(&validate_canonical/2)
  end

  step :persist,
       {ResourceWriterStep, spec: BankTransferSpec, legacy: {__MODULE__, :persist_legacy}} do
    argument(:tenant, input(:tenant))
    argument(:canonical, result(:build_canonical))
    argument(:payload_map, result(:validate_canonical))
  end

  defp validate_payload(%{payload: payload}, _ctx) do
    case BankTransferPayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, BankTransferStruct.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, BankTransferStruct.to_map(canonical)}
  end

  defp validate_canonical(%{canonical_map: canonical_map}, _ctx) do
    case ContractValidator.validate(CanonicalBankTransferContract, canonical_map) do
      :ok -> {:ok, canonical_map}
      {:error, errors} -> {:error, {:invalid_payload, errors}}
    end
  end

  @doc "Returns the compiled shared-writer step binding used by registry validation."
  @impl ResourceReactor
  def __resource_writer_step__, do: BankTransferSpec.reactor_entrypoint()

  @doc "Dispatches one trusted BankTransfer event through the shared writer."
  def persist(
        args,
        %{
          mutation_context: %MutationContext{},
          mutation_event: %MutationEventContext{}
        } = ctx
      ) do
    ResourceWriterStep.dispatch(BankTransferSpec, args, ctx)
  end

  def persist(args, ctx) do
    case {Map.get(ctx, :mutation_context), Map.get(ctx, :mutation_event)} do
      {nil, nil} -> persist_legacy(args, ctx)
      _invalid_pair -> {:error, {:persistence_failed, :mutation_context_pair_required}}
    end
  end

  @doc "Runs the classified context-free BankTransfer persistence path."
  @impl ResourceReactor
  def persist_legacy(args, ctx) do
    with {:ok, document, notifications} <-
           persist_document(
             %{
               tenant: args.tenant,
               canonical: args.canonical,
               canonical_map: args.payload_map
             },
             ctx
           ),
         {:ok, version} <-
           persist_version(
             %{
               tenant: args.tenant,
               document: document,
               canonical: args.canonical,
               payload_map: args.payload_map
             },
             ctx
           ),
         {:ok, _version} <- enqueue_policies(%{tenant: args.tenant, version: version}, ctx),
         {:ok, result} <-
           return_result(
             %{document: document, version: version, payload_map: args.payload_map},
             ctx
           ) do
      if Map.get(ctx, :defer_after_save_hooks?, false) do
        {:ok,
         %{
           document: document,
           version: version,
           payload_hash: result.payload_hash,
           legacy_unsupported?: true,
           provenance_coverage_reason: Map.fetch!(ctx, :provenance_coverage_reason),
           notifications: notifications
         }}
      else
        {:ok, result}
      end
    end
  end

  defp persist_document(%{tenant: tenant, canonical: canonical}, ctx) do
    actor = Map.get(ctx, :actor)
    defer_after_save_hooks? = Map.get(ctx, :defer_after_save_hooks?, false)

    attrs = %{
      tenant_id: tenant.id,
      connection_id: canonical.connection_id,
      source_system: canonical.source_system,
      source_id: canonical.source_id,
      transfer_number: canonical.transfer_number,
      amount: canonical.amount,
      currency: canonical.currency,
      destination_amount: canonical.destination_amount,
      destination_currency: canonical.destination_currency,
      exchange_rate: canonical.exchange_rate,
      residual_account_id: canonical.residual_account_id,
      residual_type: canonical.residual_type,
      transfer_date: canonical.transfer_date,
      memo: canonical.memo,
      from_account_id: canonical.from_account_id,
      to_account_id: canonical.to_account_id,
      status: canonical.status,
      metadata: canonical.metadata
    }

    opts = ReactorHelpers.ash_opts(tenant.id, actor)

    opts =
      if defer_after_save_hooks?,
        do: Keyword.put(opts, :return_notifications?, true),
        else: opts

    BankTransfer
    |> Changeset.for_create(:ingest, attrs, opts)
    |> Ash.create(opts)
    |> case do
      {:ok, document, notifications} -> {:ok, document, notifications}
      {:ok, document} -> {:ok, document, []}
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end

  defp return_result(%{document: document, version: version, payload_map: payload_map}, _ctx) do
    {:ok,
     %{
       document_type: "finance.bank_transfer",
       document_id: document.id,
       document_version_id: version.id,
       payload_hash: Hash.compute_hash(payload_map)
     }}
  end

  defp persist_version(
         %{
           tenant: tenant,
           document: document,
           canonical: canonical,
           payload_map: payload_map
         },
         ctx
       ) do
    actor = Map.get(ctx, :actor)

    canonical_for_version =
      canonical
      |> Map.from_struct()
      |> Map.put(:occurred_at, canonical.transfer_date)

    version_opts =
      ReactorHelpers.initial_version_opts(actor)
      |> Keyword.merge(
        payload_map: payload_map,
        canonical: canonical_for_version
      )
      |> maybe_put_legacy_identity(ctx)

    Versioning.create_version(document, "finance.bank_transfer", tenant.id, version_opts)
  end

  defp enqueue_policies(%{tenant: tenant, version: version}, _ctx) do
    case Versioning.enqueue_policies(version, tenant.id) do
      {:ok, version} -> {:ok, version}
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end

  defp maybe_put_legacy_identity(opts, %{defer_after_save_hooks?: true} = ctx) do
    Keyword.merge(opts,
      legacy_event_claim_digest: Map.fetch!(ctx, :legacy_event_claim_digest),
      legacy_intent_digest: Map.fetch!(ctx, :legacy_intent_digest),
      provenance_coverage_reason: Map.fetch!(ctx, :provenance_coverage_reason)
    )
  end

  defp maybe_put_legacy_identity(opts, _ctx), do: opts
end
