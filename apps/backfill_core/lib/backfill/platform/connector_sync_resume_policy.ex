# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.ConnectorSyncResumePolicy do
  @moduledoc """
  Host-owned safe-resume contract for connector sync checkpoints.

  Connector checkpoints intentionally lag behind provider fetches. The host
  resumes from the last committed checkpoint and relies on idempotent ingest to
  tolerate replaying records from the previous successful batch.
  """

  @strategy "lagging_checkpoint_idempotent_reingest"
  @checkpoint_timing "after_successful_batch"
  @resume_from "last_committed_checkpoint"
  @duplicate_handling "idempotent_reingest"
  @checkpoint_lag "one_completed_batch"

  def default_policy do
    %{
      "strategy" => @strategy,
      "checkpointTiming" => @checkpoint_timing,
      "resumeFrom" => @resume_from,
      "duplicateHandling" => @duplicate_handling,
      "checkpointLag" => @checkpoint_lag,
      "requiresIdempotentIngest" => true
    }
  end

  def checkpoint_metadata(previous_checkpoint, previous_cursor_value, previous_updated_at, now) do
    %{
      "strategy" => @strategy,
      "checkpointTiming" => @checkpoint_timing,
      "resumeFrom" => @resume_from,
      "duplicateHandling" => @duplicate_handling,
      "requiresIdempotentIngest" => true,
      "checkpointAdvancedAt" => DateTime.to_iso8601(now),
      "previousCheckpoint" => previous_checkpoint,
      "previousCursorValue" => previous_cursor_value,
      "previousCheckpointUpdatedAt" => datetime_response(previous_updated_at)
    }
    |> reject_nil_values()
  end

  def status_state(checkpoint, checkpoint_updated_at, latest_run) do
    %{
      "strategy" => @strategy,
      "resumeFrom" => @resume_from,
      "duplicateHandling" => @duplicate_handling,
      "requiresIdempotentIngest" => true,
      "lastCommittedCheckpoint" => checkpoint,
      "checkpointUpdatedAt" => checkpoint_updated_at,
      "latestRunStatus" => latest_run_status(latest_run),
      "latestRunCursor" => latest_run_cursor(latest_run)
    }
    |> reject_nil_values()
  end

  defp latest_run_status(nil), do: nil
  defp latest_run_status(%{status: status}), do: to_string(status)

  defp latest_run_cursor(nil), do: nil
  defp latest_run_cursor(%{current_cursor: cursor}), do: cursor

  defp datetime_response(nil), do: nil
  defp datetime_response(%DateTime{} = datetime), do: DateTime.to_iso8601(datetime)

  defp reject_nil_values(map) do
    map
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Map.new()
  end
end
