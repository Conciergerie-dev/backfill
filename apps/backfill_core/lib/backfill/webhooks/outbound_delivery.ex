# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Webhooks.OutboundDelivery do
  @moduledoc """
  Persisted outbound webhook delivery attempt state.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Backfill.Webhooks.OutboundEndpoint

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @statuses ~w(queued delivered failed)

  schema "outbound_webhook_deliveries" do
    field(:tenant_id, :binary_id)
    belongs_to(:endpoint, OutboundEndpoint)
    field(:event_id, :string)
    field(:event_key, :string)
    field(:payload, :map, default: %{})
    field(:status, :string, default: "queued")
    field(:attempts, :integer, default: 0)
    field(:response_status, :integer)
    field(:response_body, :string)
    field(:error, :string)
    field(:delivered_at, :utc_datetime_usec)

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(delivery, attrs) do
    delivery
    |> cast(attrs, [
      :tenant_id,
      :endpoint_id,
      :event_id,
      :event_key,
      :payload,
      :status,
      :attempts,
      :response_status,
      :response_body,
      :error,
      :delivered_at
    ])
    |> validate_required([:tenant_id, :endpoint_id, :event_id, :event_key, :payload, :status])
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint(:event_id, name: :outbound_webhook_deliveries_event_index)
  end
end
