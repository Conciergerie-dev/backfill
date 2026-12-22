# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Components.LinkedDocuments do
  @moduledoc "Fork: the documents linked to a bank transaction, in the inbox and the bank screen."
  use BackfillWeb, :html

  attr(:documents, :list, required: true)

  def linked_documents(assigns) do
    ~H"""
    <div :if={@documents != []} id="linked-documents" class="bg-base-200/30 rounded-lg border border-neutral p-4">
      <h3 class="text-sm font-medium text-base-content mb-3">Documents</h3>
      <ul class="space-y-2 text-sm">
        <li :for={document <- @documents} class="flex items-center gap-2">
          <.icon name="hero-paper-clip" class="size-4 shrink-0 text-base-content/60" />
          <.link
            :if={document.task_id}
            navigate={~p"/inbox?id=#{document.task_id}"}
            class="text-primary hover:underline truncate"
          >
            {document.filename}
          </.link>
          <span :if={is_nil(document.task_id)} class="truncate">{document.filename}</span>
          <span class="text-xs text-base-content/60 whitespace-nowrap">{status(document.task_status)}</span>
        </li>
      </ul>
    </div>
    """
  end

  defp status(status) when status in [:open, :in_progress, :snoozed], do: "To review"
  defp status(:resolved), do: "Approved"
  defp status(:dismissed), do: "Dismissed"
  defp status(_none), do: "Being read"
end
