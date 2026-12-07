# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.DepositReactor do
  @moduledoc """
  Ash Reactor for processing inbound deposit data.

  Orchestrates the pipeline: payload validation → canonical transformation → persistence
  → version creation → policy execution.
  Returns document metadata including payload hash for deduplication.
  """
  use Ash.Reactor

  alias Ash
  alias Ash.Changeset
  alias Backfill.Canonical.Deposit, as: DepositStruct
  alias Backfill.Contracts.Canonical.Deposit, as: CanonicalDepositContract
  alias Backfill.Contracts.Validator, as: ContractValidator
  alias Backfill.Documents.Hash
  alias Backfill.Documents.LinesPersistence
  alias Backfill.Documents.Versioning
  alias Backfill.Inbound.Finance.ReactorHelpers
  alias Backfill.Inbound.Payloads.Deposit, as: DepositPayload
  alias Backfill.Platform.EntitySerializer

  alias Backfill.Provenance.{
    MutationContext,
    MutationEventContext,
    ResourceReactor,
    ResourceWriterStep
  }

  alias Backfill.Provenance.Specs.Deposit, as: DepositSpec
  alias Backfill.Resources.Finance.Deposit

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
       {ResourceWriterStep, spec: DepositSpec, legacy: {__MODULE__, :persist_legacy}} do
    argument(:tenant, input(:tenant))
    argument(:canonical, result(:build_canonical))
    argument(:payload_map, result(:validate_canonical))
  end

  defp validate_payload(%{payload: payload}, _ctx) do
    case DepositPayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, {:invalid_payload, _} = reason} -> {:error, reason}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, DepositStruct.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, DepositStruct.to_map(canonical)}
  end

  defp validate_canonical(%{canonical_map: canonical_map}, _ctx) do
    case ContractValidator.validate(CanonicalDepositContract, canonical_map) do
      :ok -> {:ok, canonical_map}
      {:error, errors} -> {:error, {:invalid_payload, errors}}
    end
  end

  @doc "Returns the compiled shared-writer step binding used by registry validation."
  @impl ResourceReactor
  def __resource_writer_step__, do: DepositSpec.reactor_entrypoint()

  @doc "Dispatches one trusted pair through the shared writer."
  def persist(
        args,
        %{
          mutation_context: %MutationContext{},
          mutation_event: %MutationEventContext{}
        } = ctx
      ) do
    ResourceWriterStep.dispatch(DepositSpec, args, ctx)
  end

  def persist(args, ctx) do
    case {Map.get(ctx, :mutation_context), Map.get(ctx, :mutation_event)} do
      {nil, nil} -> persist_legacy(args, ctx)
      _invalid_pair -> {:error, {:persistence_failed, :mutation_context_pair_required}}
    end
  end

  @doc "Runs the explicitly classified context-free Deposit persistence path."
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
         {:ok, _lines} <-
           persist_lines(
             %{
               tenant: args.tenant,
               document: document,
               version: version,
               canonical: args.canonical
             },
             ctx
           ),
         {:ok, _version} <-
           enqueue_policies(%{tenant: args.tenant, version: version}, ctx),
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

  defp persist_document(
         %{tenant: tenant, canonical: canonical, canonical_map: _canonical_map},
         ctx
       ) do
    actor = Map.get(ctx, :actor)
    defer_after_save_hooks? = Map.get(ctx, :defer_after_save_hooks?, false)

    opts =
      tenant.id
      |> ReactorHelpers.ash_opts(actor)
      |> then(fn opts ->
        if defer_after_save_hooks?,
          do: Keyword.put(opts, :return_notifications?, true),
          else: opts
      end)

    attrs = %{
      tenant_id: tenant.id,
      connection_id: canonical.connection_id,
      source_system: canonical.source_system,
      source_id: canonical.source_id,
      subsidiary_id: canonical.subsidiary_id,
      document_number: canonical.document_number,
      status: map_status(canonical.status),
      currency: canonical.currency,
      total_amount: canonical.total_amount,
      deposit_date: canonical.deposit_date,
      memo: canonical.memo,
      deposit_to_account_id: canonical.deposit_to_account_id,
      line_count: length(List.wrap(canonical.line_items)),
      cashback_amount: canonical.cashback_amount,
      metadata: canonical.metadata
    }

    Deposit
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
       document_type: "finance.deposit",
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

    version_opts =
      ReactorHelpers.initial_version_opts(actor)
      |> Keyword.merge(
        payload_map: payload_map,
        canonical: Map.from_struct(canonical)
      )
      |> maybe_put_legacy_identity(ctx)

    Versioning.create_version(document, "finance.deposit", tenant.id, version_opts)
  end

  defp persist_lines(
         %{tenant: tenant, document: document, version: version, canonical: canonical},
         _ctx
       ) do
    lines = Enum.map(canonical.line_items, &EntitySerializer.to_map/1)

    case LinesPersistence.persist_lines(tenant.id, document.id, version.id, lines,
           authorize?: false
         ) do
      {:ok, _} = ok -> ok
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
  end

  defp enqueue_policies(%{tenant: tenant, version: version}, ctx) do
    enqueue = Map.get(ctx, :policy_enqueue_fun, &Versioning.enqueue_policies/2)

    case enqueue.(version, tenant.id) do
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

  defp map_status(nil), do: :pending
  defp map_status(:pending), do: :pending
  defp map_status(:deposited), do: :deposited
  defp map_status(:void), do: :void
  defp map_status("pending"), do: :pending
  defp map_status("deposited"), do: :deposited
  defp map_status("void"), do: :void
  defp map_status(_), do: :pending
end
