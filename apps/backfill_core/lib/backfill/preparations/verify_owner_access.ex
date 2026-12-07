# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Preparations.VerifyOwnerAccess do
  @moduledoc """
  Ash preparation that verifies the actor can read the owning record of an attachment.

  Used on Attachment `list_for_record` action. Performs a single `Ash.get/3` on
  the owning record with the actor — if the actor can't read it, the query
  returns empty results. This avoids N+1 checks because `list_for_record` takes
  `record_type` + `record_id` as arguments, so there's exactly one parent to check.
  """
  use Ash.Resource.Preparation

  alias Backfill.Attachments.RecordTypes

  @impl true
  def prepare(query, _opts, context) do
    Ash.Query.before_action(query, fn query ->
      actor = context.actor

      # System admins bypass owner checks (they already bypass policies)
      if is_map(actor) and Map.get(actor, :is_system_admin) == true do
        query
      else
        record_type = query.arguments[:record_type]
        record_id = query.arguments[:record_id]
        tenant = query.tenant

        if is_nil(record_type) or is_nil(record_id) do
          Ash.Query.add_error(query,
            field: :record_type,
            message: "record_type and record_id are required"
          )
        else
          verify_read_access(query, record_type, record_id, actor, tenant)
        end
      end
    end)
  end

  defp verify_read_access(query, record_type, record_id, actor, tenant) do
    unless RecordTypes.valid_type?(record_type) do
      raise ArgumentError, "unknown record type: #{record_type}"
    end

    module = RecordTypes.resource_module(record_type)

    case Ash.get(module, record_id, actor: actor, tenant: tenant) do
      {:ok, _record} ->
        query

      {:error, _} ->
        # Actor can't read the parent record — return empty results
        Ash.Query.filter(query, expr(false))
    end
  end
end
