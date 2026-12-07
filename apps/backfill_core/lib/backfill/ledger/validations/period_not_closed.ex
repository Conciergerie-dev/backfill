# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Validations.PeriodNotClosed do
  @moduledoc """
  Ash validation that prevents journal entries from persisting in a closed period.
  """
  use Ash.Resource.Validation

  alias Backfill.Ledger.PeriodLock

  @impl true
  def init(opts) do
    case Keyword.fetch(opts, :date_attr) do
      {:ok, attr} when is_atom(attr) -> {:ok, opts}
      _ -> {:error, "date_attr option is required and must be an atom"}
    end
  end

  @impl true
  def validate(changeset, opts, context) do
    date_attr = Keyword.fetch!(opts, :date_attr)

    date =
      Ash.Changeset.get_attribute(changeset, date_attr) ||
        Ash.Changeset.get_data(changeset, date_attr)

    tenant_id = context.tenant || changeset.tenant || tenant_attribute(changeset)

    case PeriodLock.status(tenant_id, date) do
      :open ->
        :ok

      {:locked, closed_through} ->
        validate_period_override(changeset, tenant_id, date, closed_through, context.actor)
    end
  end

  defp validate_period_override(changeset, tenant_id, date, closed_through, actor) do
    case unlock_token(changeset.context || %{}) do
      nil ->
        {:error, PeriodLock.period_closed_error(date, closed_through)}

      token ->
        verify_period_override(tenant_id, token, date, closed_through, actor)
    end
  end

  defp verify_period_override(tenant_id, token, date, closed_through, actor) do
    case PeriodLock.verify_override(tenant_id, token, actor: actor) do
      :ok ->
        :ok

      {:error, reason} ->
        {:error,
         PeriodLock.period_closed_error(date, closed_through,
           reason: override_error_message(reason, date, closed_through)
         )}
    end
  end

  defp tenant_attribute(changeset) do
    Ash.Changeset.get_attribute(changeset, :tenant_id) ||
      Ash.Changeset.get_data(changeset, :tenant_id)
  end

  defp unlock_token(context) when is_map(context) do
    Map.get(context, :period_unlock) || Map.get(context, "period_unlock")
  end

  defp override_error_message(:invalid_password, date, closed_through) do
    "Invalid closing-date password for #{Date.to_iso8601(date)}; books are closed through #{Date.to_iso8601(closed_through)}."
  end

  defp override_error_message(:password_required, date, closed_through) do
    "A closing-date password is required for #{Date.to_iso8601(date)}; books are closed through #{Date.to_iso8601(closed_through)}."
  end

  defp override_error_message(:override_not_allowed, date, closed_through) do
    "Overrides are not allowed for #{Date.to_iso8601(date)}; books are closed through #{Date.to_iso8601(closed_through)}."
  end
end
