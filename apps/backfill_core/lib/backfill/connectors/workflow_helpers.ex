# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.WorkflowHelpers do
  @moduledoc """
  Generic workflow helper functions shared across ALL connectors.

  Provides DRY implementations of common workflow steps that follow the same
  pattern regardless of which connector is used.

  For connector-specific helpers (e.g., signature verification), see the
  connector-specific WorkflowHelpers module.
  """

  alias Backfill.Inbound.SourcePayloads

  @doc """
  Generic transform step that calls a transformer module.

  Handles the standard pattern of:
  1. Extract event from payload
  2. Call transformer's from_event/1
  3. Create source payload for persistence
  4. Return canonical in payload

  Note: Connection enrichment happens automatically in WorkflowRunner after
  this step completes. Transformers should NOT add connection_id.

  ## Parameters
    - payload: Workflow payload containing :event
    - ctx: Workflow context
    - transformer_module: Module with from_event/1 function
    - connector_atom: Connector name for SourcePayloads (e.g., :stripe, :quickbooks)

  ## Returns
    - `{:ok, updated_payload, updated_ctx}` - Success with canonical in payload
    - `{:error, {:transformation_failed, reason}}` - Transformation error

  ## Example

      def handle_step(:transform, payload, ctx) do
        WorkflowHelpers.transform(payload, ctx, MyTransformer, :stripe)
      end
  """
  def transform(payload, ctx, transformer_module, connector_atom) do
    event = Map.fetch!(payload, :event)

    case transformer_module.from_event(event) do
      {:ok, canonical} ->
        source_payload = SourcePayloads.from_webhook(connector_atom, event)
        ctx = Map.put(ctx, :source_payload, source_payload)
        # Connection enrichment happens automatically in WorkflowRunner
        {:ok, Map.put(payload, :canonical, canonical), ctx}

      {:skip, reason} ->
        # Event should be skipped without error (e.g., charge.updated for pending charges)
        {:stop, {:skipped, reason}}

      {:error, reason} ->
        {:error, {:transformation_failed, reason}}
    end
  end

  @doc """
  Generic ingest step that calls a workflow processor.

  Handles the standard pattern of:
  1. Extract canonical from payload
  2. Extract tenant from context
  3. Call workflow processor's process/2
  4. Return ingestion result in payload

  ## Parameters
    - payload: Workflow payload containing :canonical
    - ctx: Workflow context containing :tenant
    - workflow_module: Module with process/2 function (tenant, canonical)

  ## Returns
    - `{:ok, updated_payload}` - Success with ingestion_result in payload
    - `{:error, {:ingestion_failed, reason}}` - Ingestion error

  ## Example

      def handle_step(:ingest, payload, ctx) do
        WorkflowHelpers.ingest(payload, ctx, CustomerWorkflow)
      end
  """
  def ingest(payload, ctx, workflow_module) do
    canonical = Map.fetch!(payload, :canonical)
    tenant = Map.fetch!(ctx, :tenant)

    case workflow_module.process(tenant, canonical) do
      {:ok, result} -> {:ok, Map.put(payload, :ingestion_result, result)}
      {:error, reason} -> {:error, {:ingestion_failed, reason}}
    end
  end
end
