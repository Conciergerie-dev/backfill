# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workflows do
  @moduledoc """
  Helper functions for recording workflow step executions.
  """
  require Ash.Query

  alias Ash.Changeset
  alias Ash.Query
  alias Backfill.Resources.WorkflowExecution

  def start_step(attrs) do
    tenant_id = Map.fetch!(attrs, :tenant_id)

    WorkflowExecution
    |> Changeset.for_create(
      :create,
      Map.put(attrs, :status, "running")
      |> Map.put(:started_at, current_time()),
      tenant: tenant_id
    )
    |> Ash.create(authorize?: false, tenant: tenant_id)
  end

  def finish_step(%WorkflowExecution{} = execution, status, opts \\ %{}) do
    execution
    |> Changeset.for_update(
      :update,
      %{
        status: status,
        finished_at: current_time(),
        error: Map.get(opts, :error, execution.error),
        document_id: Map.get(opts, :document_id, execution.document_id),
        document_version_id: Map.get(opts, :document_version_id, execution.document_version_id)
      },
      tenant: execution.tenant_id
    )
    |> Ash.update(authorize?: false, tenant: execution.tenant_id)
  end

  def list_by_document(doc_id) do
    WorkflowExecution
    |> Query.filter(document_id: doc_id)
    |> Ash.read!(authorize?: false)
  end

  defp current_time do
    DateTime.utc_now() |> DateTime.truncate(:second)
  end
end
