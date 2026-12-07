# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ExpenseReactor do
  @moduledoc """
  Ash Reactor for processing inbound expense data.

  Orchestrates the pipeline: payload validation → canonical transformation →
  document/version persistence → policy execution enqueuing. Handles quarantine on validation errors.
  Returns document metadata including payload hash for deduplication.

  Note: Category-to-account routing is now handled by posting rules in the ExpensePack policy,
  which queries AccountingPolicy records to resolve the expense account.
  """
  use Ash.Reactor

  alias Ash
  alias Ash.Changeset
  alias Backfill.Canonical.Expense, as: ExpenseStruct
  alias Backfill.Contracts.Canonical.Expense, as: CanonicalExpenseContract
  alias Backfill.Contracts.Validator, as: ContractValidator
  alias Backfill.Documents.Hash
  alias Backfill.Documents.LinesPersistence
  alias Backfill.Documents.Versioning
  alias Backfill.Inbound.Finance.ReactorHelpers
  alias Backfill.Inbound.Payloads.Expense, as: ExpensePayload
  alias Backfill.Platform.EntitySerializer

  alias Backfill.Provenance.{
    MutationContext,
    MutationEventContext,
    ResourceReactor,
    ResourceWriterStep
  }

  alias Backfill.Provenance.Specs.Expense, as: ExpenseSpec
  alias Backfill.Resources.Finance.Expense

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
       {ResourceWriterStep, spec: ExpenseSpec, legacy: {__MODULE__, :persist_legacy}} do
    argument(:tenant, input(:tenant))
    argument(:canonical, result(:build_canonical))
    argument(:payload_map, result(:validate_canonical))
  end

  @doc "Runs the exact validated canonical-map seam consumed by the shared writer."
  @spec canonical_payload(map()) :: {:ok, map()} | {:error, term()}
  def canonical_payload(payload) when is_map(payload) do
    with {:ok, validated} <- validate_payload(%{payload: payload}, %{}),
         {:ok, canonical} <- build_canonical(%{payload: validated}, %{}),
         {:ok, canonical_map} <- canonical_map(%{canonical: canonical}, %{}) do
      validate_canonical(%{canonical_map: canonical_map}, %{})
    end
  end

  def canonical_payload(_payload), do: {:error, {:invalid_payload, :map_required}}

  defp validate_payload(%{payload: payload}, _ctx) do
    case ExpensePayload.validate(payload) do
      {:ok, validated} -> {:ok, validated}
      {:error, reason} -> {:error, {:invalid_payload, reason}}
    end
  end

  defp build_canonical(%{payload: payload}, _ctx) do
    {:ok, ExpenseStruct.from_payload(payload)}
  end

  defp canonical_map(%{canonical: canonical}, _ctx) do
    {:ok, ExpenseStruct.to_map(canonical)}
  end

  defp validate_canonical(%{canonical_map: canonical_map}, _ctx) do
    case ContractValidator.validate(CanonicalExpenseContract, canonical_map) do
      :ok -> {:ok, canonical_map}
      {:error, errors} -> {:error, {:invalid_payload, errors}}
    end
  end

  @doc "Returns the compiled shared-writer step binding used by registry validation."
  @impl ResourceReactor
  def __resource_writer_step__, do: ExpenseSpec.reactor_entrypoint()

  @doc "Dispatches one trusted pair through the shared writer."
  def persist(
        args,
        %{
          mutation_context: %MutationContext{},
          mutation_event: %MutationEventContext{}
        } = ctx
      ) do
    ResourceWriterStep.dispatch(ExpenseSpec, args, ctx)
  end

  def persist(args, ctx) do
    case {Map.get(ctx, :mutation_context), Map.get(ctx, :mutation_event)} do
      {nil, nil} -> persist_legacy(args, ctx)
      _invalid_pair -> {:error, {:persistence_failed, :mutation_context_pair_required}}
    end
  end

  @doc "Runs the explicitly classified context-free Expense persistence path."
  @impl ResourceReactor
  def persist_legacy(args, ctx) do
    with {:ok, document, notifications} <-
           persist_document(
             %{tenant: args.tenant, canonical_map: args.payload_map},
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
         {:ok, result} <-
           enqueue_policies(
             %{
               tenant: args.tenant,
               document: document,
               version: version,
               payload_map: args.payload_map
             },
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

  defp persist_document(%{tenant: tenant, canonical_map: canonical_map}, ctx) do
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

    args = %{tenant_id: tenant.id, canonical: canonical_map}

    changeset =
      Expense
      |> Changeset.new()
      |> Changeset.set_arguments(args)
      |> Changeset.for_create(:ingest, %{}, opts)

    case Ash.create(changeset, opts) do
      {:ok, document, notifications} -> {:ok, document, notifications}
      {:ok, document} -> {:ok, document, []}
      {:error, reason} -> {:error, {:persistence_failed, reason}}
    end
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
      |> Map.put(:occurred_at, canonical.expense_date)

    version_opts =
      ReactorHelpers.initial_version_opts(actor)
      |> Keyword.merge(
        payload_map: payload_map,
        canonical: canonical_for_version
      )
      |> maybe_put_legacy_identity(ctx)

    Versioning.create_version(document, "finance.expense", tenant.id, version_opts)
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

  defp enqueue_policies(
         %{
           tenant: tenant,
           document: document,
           version: version,
           payload_map: payload_map
         },
         ctx
       ) do
    enqueue = Map.get(ctx, :policy_enqueue_fun, &Versioning.enqueue_policies/2)

    case enqueue.(version, tenant.id) do
      {:ok, _version} ->
        {:ok,
         %{
           document_type: "finance.expense",
           document_id: document.id,
           document_version_id: version.id,
           payload_hash: Hash.compute_hash(payload_map)
         }}

      {:error, reason} ->
        {:error, {:persistence_failed, reason}}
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
