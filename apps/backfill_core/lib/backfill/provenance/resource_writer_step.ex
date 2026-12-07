# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceWriterStep do
  @moduledoc """
  Trusted-context persistence branch shared by registered resource reactors.

  A complete trusted group/event pair uses the registered shared writer. A
  compiled reactor step may explicitly configure a context-free legacy callback,
  which is invoked only when both contexts are absent; a partial pair fails closed.
  The shared-writer contract validates the trusted branch only. Any legacy MFA is
  separately classified and enforced by `GlMutationRegistry`, BF003, and
  `ReactorComplianceTest`.
  """

  use Reactor.Step

  alias Backfill.Provenance.{MutationContext, MutationEventContext}

  @impl true
  def run(args, ctx, opts) when is_map(args) and is_map(ctx) and is_list(opts) do
    spec = Keyword.fetch!(opts, :spec)

    case {Map.get(ctx, :mutation_context), Map.get(ctx, :mutation_event)} do
      {%MutationContext{}, %MutationEventContext{}} ->
        dispatch(spec, args, ctx)

      {nil, nil} ->
        case Keyword.get(opts, :legacy) do
          {module, function} when is_atom(module) and is_atom(function) ->
            apply(module, function, [args, ctx])

          nil ->
            {:error, {:persistence_failed, :mutation_context_pair_required}}
        end

      _invalid_pair ->
        {:error, {:persistence_failed, :mutation_context_pair_required}}
    end
  end

  @doc "Dispatches a complete trusted context pair through the registered shared writer."
  @spec dispatch(module(), map(), map()) :: {:ok, map()} | {:error, term()}
  def dispatch(
        spec,
        args,
        %{
          mutation_context: %MutationContext{} = mutation_context,
          mutation_event: %MutationEventContext{} = mutation_event
        } = ctx
      )
      when is_atom(spec) and is_map(args) do
    opts =
      [
        actor: Map.get(ctx, :actor),
        finalize_group?:
          Map.get(
            ctx,
            :finalize_mutation_group?,
            MutationContext.single_command?(mutation_context)
          ),
        command_action: Map.get(ctx, :command_action),
        semantic_action: Map.get(ctx, :semantic_action)
      ]
      |> maybe_put(:policy_enqueue_fun, Map.get(ctx, :policy_enqueue_fun))
      |> maybe_put(:source_evidence, Map.get(ctx, :source_evidence))
      |> maybe_put(:source_evidence_input, Map.get(ctx, :source_evidence_input))
      |> maybe_put(
        :source_evidence_request_identity,
        Map.get(ctx, :source_evidence_request_identity)
      )
      |> maybe_put(:atomic_companion, Map.get(ctx, :atomic_companion))
      |> maybe_put(:atomic_companion_evidence, Map.get(ctx, :atomic_companion_evidence))

    case spec.writer().persist(
           spec,
           args.tenant,
           args.canonical,
           args.payload_map,
           mutation_context,
           mutation_event,
           opts
         ) do
      {:ok, %{legacy_unsupported?: true} = result} ->
        {:ok,
         %{
           document_type: spec.document_type(),
           document_id: result.document.id,
           document_version_id: result.version.id,
           payload_hash: result.payload_hash,
           provenance_coverage: :legacy_unsupported,
           provenance_coverage_reason: result.provenance_coverage_reason
         }}

      {:ok, result} ->
        response = %{
          document_type: spec.document_type(),
          document_id: result.document.id,
          document_version_id: result.version.id,
          payload_hash: result.payload_hash,
          mutation_group_id: result.mutation_group.id,
          mutation_id: result.mutation.id,
          mutation_outcome: result.outcome
        }

        response =
          case Map.get(result, :deferred_notifications, []) do
            [] -> response
            notifications -> Map.put(response, :deferred_notifications, notifications)
          end

        {:ok, response}

      {:error, reason} ->
        {:error, {:persistence_failed, reason}}
    end
  end

  def dispatch(_spec, _args, _ctx),
    do: {:error, {:persistence_failed, :mutation_context_pair_required}}

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, value), do: Keyword.put(opts, key, value)
end
