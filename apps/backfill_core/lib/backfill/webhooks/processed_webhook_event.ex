# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Webhooks.ProcessedWebhookEvent do
  @moduledoc """
  Platform-level webhook event deduplication state.
  """

  use Ecto.Schema

  alias Backfill.Repo
  alias Ecto.Adapters.SQL

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id

  schema "processed_webhook_events" do
    field(:event_id, :string)
    field(:status, :string)
    field(:attempts, :integer)

    timestamps(type: :utc_datetime_usec)
  end

  def receive_event(event_id) when is_binary(event_id) and event_id != "" do
    query = """
    INSERT INTO processed_webhook_events (event_id, status, attempts, inserted_at, updated_at)
    VALUES ($1, 'received', 1, now(), now())
    ON CONFLICT (event_id) DO UPDATE
    SET attempts = processed_webhook_events.attempts + 1,
        updated_at = now()
    RETURNING status, attempts
    """

    case SQL.query(Repo, query, [event_id]) do
      {:ok, %{rows: [[status, attempts]]}} ->
        {:ok, %{event_id: event_id, status: status, attempts: attempts}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def mark_processed(event_id), do: mark_status(event_id, "processed")
  def mark_failed(event_id), do: mark_status(event_id, "failed")

  defp mark_status(event_id, status) do
    query = """
    UPDATE processed_webhook_events
    SET status = $2,
        updated_at = now()
    WHERE event_id = $1
    """

    case SQL.query(Repo, query, [event_id, status]) do
      {:ok, _result} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end
end
