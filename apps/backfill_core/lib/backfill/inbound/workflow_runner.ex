# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.WorkflowRunner do
  @moduledoc """
  Executes inbound workflows defined by `Backfill.Connectors.InboundWorkflow`.
  Handles step execution, context management, telemetry, and error handling (retries, quarantine).

  ## Source Payload Persistence

  Automatically persists raw source payloads after successful `:ingest` steps.
  Connectors should set `ctx.source_payload` (via `{:ok, payload, ctx}` return) before
  the ingest step. Use `Backfill.Inbound.SourcePayloads.from_webhook/2` to build the map.

  Example in a workflow step:

      def handle_step(:transform, payload, ctx) do
        source_payload = SourcePayloads.from_webhook(:stripe, payload.event)
        ctx = Map.put(ctx, :source_payload, source_payload)
        {:ok, Map.put(payload, :canonical, canonical), ctx}
      end
  """

  alias Backfill.Inbound.SourcePayloads
  alias Backfill.Quarantine
  alias Backfill.Workflows
  require Logger

  @doc """
  Runs the given workflow module for a tenant and payload.
  """
  def run(workflow_module, tenant, payload, opts \\ []) do
    context = initial_context(tenant, workflow_module)
    workflow_name = workflow_module.workflow_name()
    quarantine? = Keyword.get(opts, :quarantine?, true)

    Logger.info("[#{workflow_name}] Starting workflow for tenant #{tenant.id}")

    workflow_module.steps()
    |> Enum.reduce_while({:ok, payload, context}, fn step_def, {:ok, current_payload, ctx} ->
      {step_name, opts} = normalize_step(step_def)
      ctx = Map.put(ctx, :opts, opts)

      run_step(workflow_module, step_name, current_payload, ctx)
      |> handle_step_result(tenant, workflow_name, step_name, current_payload, ctx, quarantine?)
    end)
    |> finalize_workflow_result()
  end

  defp handle_step_result(
         result,
         tenant,
         workflow_name,
         step_name,
         current_payload,
         ctx,
         quarantine?
       ) do
    case result do
      {:ok, next_payload} ->
        enriched_payload = auto_enrich_after_transform(step_name, next_payload)
        run_post_step_hooks(step_name, enriched_payload, ctx, tenant, workflow_name)
        {:cont, {:ok, enriched_payload, ctx}}

      {:ok, next_payload, new_ctx} ->
        enriched_payload = auto_enrich_after_transform(step_name, next_payload)
        run_post_step_hooks(step_name, enriched_payload, new_ctx, tenant, workflow_name)
        {:cont, {:ok, enriched_payload, new_ctx}}

      {:error, reason} ->
        # Only quarantine if not already quarantined by inner workflow (ReactorHelpers)
        maybe_quarantine_error(
          quarantine?,
          tenant,
          workflow_name,
          step_name,
          reason,
          current_payload
        )

        {:halt, {:error, reason}}

      {:retry, reason} ->
        Logger.warning("[#{workflow_name}] Step #{step_name} requested retry: #{inspect(reason)}")
        {:halt, {:error, {:retry_requested, reason}}}

      {:quarantine, reason} ->
        maybe_quarantine(quarantine?, tenant, workflow_name, step_name, reason, current_payload)

        {:halt, {:error, {:quarantined, reason}}}

      {:stop, reason} ->
        {:halt, {:ok, {:stopped, reason}}}
    end
  end

  # Automatically enrich canonical with connection metadata after transform step
  defp auto_enrich_after_transform(:transform, payload) do
    case {Map.get(payload, :canonical), Map.get(payload, :connection)} do
      {canonical, connection} when is_map(canonical) and not is_nil(connection) ->
        enriched =
          Map.merge(canonical, %{
            "connection_id" => connection.id,
            "id" => canonical["source_id"]
          })

        Map.put(payload, :canonical, enriched)

      _ ->
        payload
    end
  end

  defp auto_enrich_after_transform(_step, payload), do: payload

  # Post-step hooks for automatic behavior after step completion

  # Standard workflows: persist after :ingest (version created by reactor)
  defp run_post_step_hooks(:ingest, payload, ctx, tenant, workflow_name) do
    persist_source_payload_if_present(payload, ctx, tenant, workflow_name)
  end

  # Non-standard workflows: persist after :persist_version if not already done
  defp run_post_step_hooks(:persist_version, payload, ctx, tenant, workflow_name) do
    persist_source_payload_after_version(payload, ctx, tenant, workflow_name)
  end

  defp run_post_step_hooks(_step, _payload, _ctx, _tenant, _workflow_name), do: :ok

  # Automatically persist source payload after successful ingest
  defp persist_source_payload_if_present(payload, ctx, tenant, workflow_name) do
    source_payload = Map.get(ctx, :source_payload)
    ingestion_result = Map.get(payload, :ingestion_result)
    version_id = get_in(ingestion_result || %{}, [:document_version_id])

    do_persist_source_payload(source_payload, version_id, tenant, workflow_name)
  end

  defp do_persist_source_payload(nil, _version_id, _tenant, _workflow_name), do: :ok

  defp do_persist_source_payload(_source_payload, nil, _tenant, workflow_name) do
    Logger.warning("[#{workflow_name}] No document_version_id, skipping source payload")
    :ok
  end

  defp do_persist_source_payload(source_payload, version_id, tenant, workflow_name) do
    version = %{id: version_id}

    case SourcePayloads.persist(tenant, version, source_payload) do
      {:ok, _} ->
        Logger.debug("[#{workflow_name}] Source payload persisted for version #{version_id}")

      {:error, reason} ->
        Logger.warning("[#{workflow_name}] Failed to persist source payload: #{inspect(reason)}")
    end
  end

  # For workflows with explicit :persist_version step (non-reactor based)
  defp persist_source_payload_after_version(payload, ctx, tenant, workflow_name) do
    source_payload = Map.get(ctx, :source_payload)
    version = Map.get(payload, :version)

    cond do
      is_nil(source_payload) ->
        :ok

      is_nil(version) ->
        Logger.warning(
          "[#{workflow_name}] Source payload present but no version found after persist_version"
        )

        :ok

      true ->
        case SourcePayloads.persist(tenant, version, source_payload) do
          {:ok, _} ->
            Logger.debug("[#{workflow_name}] Source payload persisted for version #{version.id}")

          {:error, reason} ->
            Logger.warning(
              "[#{workflow_name}] Failed to persist source payload: #{inspect(reason)}"
            )
        end
    end
  end

  defp finalize_workflow_result({:ok, {:stopped, reason}}), do: {:ok, {:stopped, reason}}
  defp finalize_workflow_result({:ok, final_payload, _ctx}), do: {:ok, final_payload}
  defp finalize_workflow_result(error), do: error

  defp normalize_step(step) when is_atom(step), do: {step, []}
  defp normalize_step({step, opts}), do: {step, opts}

  defp initial_context(tenant, _module) do
    %{
      tenant: tenant,
      tenant_id: tenant.id,
      # In a real app we might load connector config here
      # Placeholder
      auth: %{}
    }
  end

  defp run_step(module, step, payload, ctx) do
    workflow_name = module.workflow_name()
    attrs = %{workflow: workflow_name, step: to_string(step), tenant_id: ctx.tenant_id}
    provider = workflow_provider(workflow_name)

    case Workflows.start_step(attrs) do
      {:ok, execution} ->
        :telemetry.span(
          [:backfill, :workflow, :step],
          telemetry_step_meta(ctx, workflow_name, provider, step, payload),
          fn ->
            result = execute_and_record_step(module, step, payload, ctx, execution, workflow_name)
            {result, %{provider: provider}}
          end
        )

      {:error, reason} ->
        {:error, {:workflow_start_failed, reason}}
    end
  end

  defp telemetry_step_meta(ctx, workflow_name, provider, step, payload) do
    %{
      tenant_id: ctx.tenant_id,
      provider: provider,
      workflow: workflow_name,
      step: step,
      connection_id: payload[:connection] && payload[:connection].id,
      document_type: Map.get(payload, :document_type),
      event_id: Map.get(payload, :event_id),
      version_id: get_in(payload, [:ingestion_result, :document_version_id]),
      document_id: get_in(payload, [:ingestion_result, :document_id])
    }
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp workflow_provider(workflow_name) when is_binary(workflow_name) do
    case String.split(workflow_name, ".", parts: 2) do
      [provider | _] -> provider
      _ -> workflow_name
    end
  end

  defp execute_and_record_step(module, step, payload, ctx, execution, workflow_name) do
    started = System.monotonic_time()

    result =
      try do
        module.handle_step(step, payload, ctx)
      rescue
        e -> {:exception, e, __STACKTRACE__}
      end

    duration = System.monotonic_time() - started
    telemetry_meta = %{tenant_id: ctx.tenant_id, workflow: workflow_name, step: step}

    record_step_result(result, execution, workflow_name, step, duration, telemetry_meta)
  end

  defp record_step_result(result, execution, workflow_name, step, duration, telemetry_meta) do
    case result do
      {:ok, _} = success ->
        Workflows.finish_step(execution, "completed")
        emit_telemetry(workflow_name, step, :ok, duration, telemetry_meta)
        success

      {:ok, _, _} = success ->
        Workflows.finish_step(execution, "completed")
        emit_telemetry(workflow_name, step, :ok, duration, telemetry_meta)
        success

      {:stop, reason} ->
        Workflows.finish_step(execution, "skipped", %{reason: inspect(reason)})
        emit_telemetry(workflow_name, step, :skipped, duration, telemetry_meta)
        {:stop, reason}

      {:error, reason} ->
        Workflows.finish_step(execution, "failed", %{error: inspect(reason)})
        emit_telemetry(workflow_name, step, :error, duration, telemetry_meta)
        {:error, reason}

      {:retry, reason} ->
        Workflows.finish_step(execution, "retry", %{reason: inspect(reason)})
        emit_telemetry(workflow_name, step, :retry, duration, telemetry_meta)
        {:retry, reason}

      {:quarantine, reason} ->
        Workflows.finish_step(execution, "quarantined", %{reason: inspect(reason)})
        emit_telemetry(workflow_name, step, :quarantined, duration, telemetry_meta)
        {:quarantine, reason}

      {:exception, e, stack} ->
        Workflows.finish_step(execution, "failed", %{error: Exception.format(:error, e, stack)})
        emit_telemetry(workflow_name, step, :exception, duration, telemetry_meta)

        Logger.error(
          "[#{workflow_name}] Exception in #{step}: #{Exception.format(:error, e, stack)}"
        )

        {:error, e}
    end
  end

  defp quarantine!(tenant, workflow, step, reason, payload) do
    attrs = %{
      workflow: workflow,
      reason: format_reason(reason),
      payload: payload,
      details: %{step: step, error: inspect(reason)},
      tenant_id: tenant.id
    }

    Quarantine.create(attrs)
  end

  defp maybe_quarantine_error(false, _tenant, _workflow, _step, _reason, _payload), do: :ok

  defp maybe_quarantine_error(true, tenant, workflow, step, reason, payload) do
    unless already_quarantined?(reason) do
      quarantine!(tenant, workflow, to_string(step), reason, payload)
    end
  end

  defp maybe_quarantine(false, _tenant, _workflow, _step, _reason, _payload), do: :ok

  defp maybe_quarantine(true, tenant, workflow, step, reason, payload) do
    quarantine!(tenant, workflow, to_string(step), reason, payload)
  end

  defp format_reason(reason) when is_binary(reason), do: reason
  defp format_reason(reason) when is_atom(reason), do: Atom.to_string(reason)

  defp format_reason({type, _details}) when is_atom(type),
    do: Atom.to_string(type)

  defp format_reason(reason), do: inspect(reason)

  # Check if error was already quarantined by inner workflow (ReactorHelpers)
  defp already_quarantined?({:ingestion_failed, inner}), do: already_quarantined?(inner)
  defp already_quarantined?({_type, _errors, %{quarantine_id: id}}) when not is_nil(id), do: true
  defp already_quarantined?({_type, %{quarantine_id: id}}) when not is_nil(id), do: true
  defp already_quarantined?(_), do: false

  defp emit_telemetry(workflow, step, status, duration, meta) do
    :telemetry.execute(
      [:backfill, :workflow, :step],
      %{duration: duration},
      Map.merge(meta, %{status: status, workflow: workflow, step: step})
    )
  end
end
