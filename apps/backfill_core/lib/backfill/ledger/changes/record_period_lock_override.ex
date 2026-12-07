# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Changes.RecordPeriodLockOverride do
  @moduledoc """
  Records an explicit audit event after a successful period-close override.
  """
  use Ash.Resource.Change

  alias Ash.Changeset
  alias Backfill.Ledger.PeriodLock

  @impl true
  def change(changeset, _opts, context) do
    Changeset.after_action(changeset, fn changeset, record ->
      changeset_context = changeset.context || %{}

      token =
        Map.get(changeset_context, :period_unlock) || Map.get(changeset_context, "period_unlock")

      with token when not is_nil(token) <- token,
           %Date{} = entry_date <- Map.get(record, :entry_date),
           {:locked, closed_through} <- PeriodLock.status(record.tenant_id, entry_date) do
        PeriodLock.record_override(
          record.tenant_id,
          override_attrs(
            record,
            entry_date,
            closed_through,
            changeset,
            changeset_context,
            context
          )
        )
      end

      {:ok, record}
    end)
  end

  defp override_attrs(record, entry_date, closed_through, changeset, changeset_context, context) do
    %{
      date: entry_date,
      closed_through: closed_through,
      actor: context.actor,
      reason: Map.get(changeset_context, :period_unlock_reason),
      context:
        Map.merge(
          %{"journal_entry_id" => record.id, "action" => to_string(changeset.action.name)},
          period_unlock_context(changeset_context)
        )
    }
  end

  defp period_unlock_context(changeset_context) do
    case Map.get(changeset_context, :period_unlock_context, %{}) do
      value when is_map(value) -> value
      _ -> %{}
    end
  end
end
