# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Changes.VersionAfterMutation do
  @moduledoc """
  Ash change that creates a `CanonicalVersion` and enqueues
  `RunPoliciesWorker` after a successful mutation.

  Attach to update actions where a generic payload (all struct fields)
  is sufficient. For documents with line items that come from form state,
  call `Versioning.create_version_and_enqueue/4` directly with a
  pre-built `:payload_map` instead.

  ## Options

    * `:document_type` (required) — e.g. `"finance.bank_transfer"`
  """
  use Ash.Resource.Change

  require Logger

  alias Backfill.Documents.Versioning

  @impl true
  def change(changeset, opts, context) do
    document_type = Keyword.fetch!(opts, :document_type)
    actor = Map.get(context, :actor)

    Ash.Changeset.after_action(changeset, fn action_changeset, record ->
      handle_after_action(action_changeset, record, document_type, actor)
    end)
  end

  defp handle_after_action(
         %{context: %{provenance_bank_transfer_writer?: true}},
         record,
         "finance.bank_transfer",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(_action_changeset, record, document_type, actor) do
    case Versioning.create_version_and_enqueue(
           record,
           document_type,
           record.tenant_id,
           actor: actor
         ) do
      {:ok, _version} ->
        {:ok, record}

      {:error, reason} ->
        Logger.error("VersionAfterMutation failed",
          document_id: record.id,
          document_type: document_type,
          reason: inspect(reason)
        )

        {:ok, record}
    end
  end
end
