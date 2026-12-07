# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Notifiers.ImportJobNotifier do
  @moduledoc """
  Ash notifier that broadcasts import job progress updates via PubSub.

  Broadcasts to topic "import_job:{job_id}" with message:
    {:import_progress, job_id, %{status: status, progress_percent: percent, ...}}
  """
  use Ash.Notifier

  @broadcast_actions [:record_progress, :complete, :fail, :cancel, :pause, :resume, :start]

  @impl true
  def notify(%Ash.Notifier.Notification{resource: _resource, action: %{name: action}, data: job})
      when action in @broadcast_actions do
    topic = "import_job:#{job.id}"

    progress = %{
      status: job.status,
      progress_percent: decimal_to_float(job.progress_percent),
      items_imported: job.items_imported,
      items_failed: job.items_failed,
      items_skipped: job.items_skipped,
      total_items: job.total_items,
      current_cursor: job.current_cursor,
      completed_at: job.completed_at,
      last_error: job.last_error
    }

    Phoenix.PubSub.broadcast(Backfill.PubSub, topic, {:import_progress, job.id, progress})

    :ok
  end

  def notify(_notification), do: :ok

  defp decimal_to_float(nil), do: nil
  defp decimal_to_float(%Decimal{} = d), do: Decimal.to_float(d)
  defp decimal_to_float(other), do: other
end
