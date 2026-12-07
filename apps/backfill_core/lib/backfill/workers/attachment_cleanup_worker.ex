# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.AttachmentCleanupWorker do
  @moduledoc """
  Oban worker that deletes a storage blob after its attachment record
  has been destroyed.

  Runs on the `default` queue with up to 3 attempts. Storage delete
  is idempotent — deleting a non-existent blob returns `:ok`.
  """
  use Oban.Worker, queue: :default, max_attempts: 3, tags: ["attachments"]

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"storage_path" => storage_path}}) do
    case Backfill.Storage.delete_attachment(storage_path) do
      :ok ->
        Logger.info("[AttachmentCleanupWorker] Deleted blob: #{storage_path}")
        :ok

      {:error, reason} ->
        Logger.error(
          "[AttachmentCleanupWorker] Failed to delete blob: #{storage_path}, reason: #{inspect(reason)}"
        )

        {:error, reason}
    end
  end
end
