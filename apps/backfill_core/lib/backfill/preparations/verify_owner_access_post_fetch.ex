# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Preparations.VerifyOwnerAccessPostFetch do
  @moduledoc """
  Ash preparation for `get_by_id` that verifies owner access after the
  attachment row is fetched.

  Unlike `list_for_record` where `record_type` + `record_id` are known
  arguments, `get_by_id` only has the attachment ID — the owning record
  info isn't known until the row is loaded. This preparation adds an
  `after_action` hook that checks the actor can read the owning record.
  If not, it returns `{:ok, nil}` as if the attachment doesn't exist.
  """
  use Ash.Resource.Preparation

  alias Backfill.Attachments.RecordTypes

  @impl true
  def prepare(query, _opts, context) do
    actor = context.actor

    # System admins bypass owner checks
    if is_map(actor) and Map.get(actor, :is_system_admin) == true do
      query
    else
      Ash.Query.after_action(query, fn _query, results ->
        filtered =
          Enum.filter(results, fn attachment ->
            can_read_owner?(attachment, actor, query.tenant)
          end)

        {:ok, filtered}
      end)
    end
  end

  defp can_read_owner?(attachment, actor, tenant) do
    record_type = attachment.record_type
    record_id = attachment.record_id

    if RecordTypes.valid_type?(record_type) do
      module = RecordTypes.resource_module(record_type)

      case Ash.get(module, record_id, actor: actor, tenant: tenant) do
        {:ok, _} -> true
        {:error, _} -> false
      end
    else
      false
    end
  end
end
