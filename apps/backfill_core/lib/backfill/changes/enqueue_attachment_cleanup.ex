# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Changes.EnqueueAttachmentCleanup do
  @moduledoc """
  Ash change that enqueues an Oban job to delete the storage blob
  after an attachment record is destroyed.

  DB record deletion is synchronous; storage blob cleanup is async
  and retryable. If the Oban job fails, the blob is orphaned (no
  DB row pointing at it) — a future sweep can clean up.
  """
  use Ash.Resource.Change

  @impl true
  def change(changeset, _opts, _context) do
    Ash.Changeset.after_action(changeset, fn _changeset, destroyed_record ->
      # Runs inside the destroy transaction. Oban.insert! raises on failure,
      # rolling back the transaction so the record is NOT destroyed and no
      # blob is orphaned. On success, both the delete and the job commit atomically.
      %{storage_path: destroyed_record.storage_path}
      |> Backfill.Workers.AttachmentCleanupWorker.new()
      |> Oban.insert!()

      {:ok, destroyed_record}
    end)
  end
end
