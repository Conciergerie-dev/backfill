# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Money.OperationalEvents do
  @moduledoc "Best-effort durable currency safety events for operational review."

  alias Backfill.Resources.CurrencyOperationalEvent

  require Logger

  @spec record(String.t(), atom(), keyword()) :: :ok
  def record(tenant_id, event_type, opts \\ []) do
    attrs = %{
      tenant_id: tenant_id,
      event_type: event_type,
      currency: Keyword.get(opts, :currency),
      reason: Keyword.get(opts, :reason),
      source: Keyword.fetch!(opts, :source),
      metadata: Keyword.get(opts, :metadata, %{}),
      occurred_at: DateTime.utc_now()
    }

    case CurrencyOperationalEvent
         |> Ash.Changeset.for_create(:record, attrs)
         |> Ash.create(tenant: tenant_id, authorize?: false) do
      {:ok, _event} ->
        :ok

      {:error, error} ->
        Logger.warning("Unable to persist currency operational event",
          tenant_id: tenant_id,
          event_type: event_type,
          error: inspect(error)
        )

        :ok
    end
  rescue
    error ->
      Logger.warning("Unable to build currency operational event",
        tenant_id: tenant_id,
        event_type: event_type,
        error: Exception.message(error)
      )

      :ok
  end
end
