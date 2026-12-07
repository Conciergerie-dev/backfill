# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Webhooks.OutboundEndpoint do
  @moduledoc """
  API-managed outbound webhook endpoint subscription.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Backfill.Platform.HttpAllowlist
  alias Backfill.Webhooks.Events

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @statuses ~w(active disabled)

  schema "outbound_webhook_endpoints" do
    field(:tenant_id, :binary_id)
    field(:url, :string)
    field(:description, :string)
    field(:event_types, {:array, :string}, default: [])
    field(:secret, Backfill.Encrypted.Binary)
    field(:secret_prefix, :string)
    field(:status, :string, default: "active")
    field(:last_success_at, :utc_datetime_usec)
    field(:last_failure_at, :utc_datetime_usec)

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(endpoint, attrs) do
    endpoint
    |> cast(attrs, [
      :tenant_id,
      :url,
      :description,
      :event_types,
      :secret,
      :secret_prefix,
      :status,
      :last_success_at,
      :last_failure_at
    ])
    |> validate_required([:tenant_id, :url, :event_types, :secret, :secret_prefix, :status])
    |> validate_inclusion(:status, @statuses)
    |> validate_length(:event_types, min: 1)
    |> validate_event_types()
    |> validate_url()
  end

  defp validate_event_types(changeset) do
    validate_change(changeset, :event_types, fn :event_types, event_types ->
      valid_event_types = ["*" | Events.event_keys()]
      invalid = Enum.reject(event_types || [], &(&1 in valid_event_types))

      if invalid == [] do
        []
      else
        [event_types: "contains unsupported event types: #{Enum.join(invalid, ", ")}"]
      end
    end)
  end

  defp validate_url(changeset) do
    validate_change(changeset, :url, fn :url, url ->
      with :ok <- validate_https_url(url),
           :ok <- validate_allowlisted_url(url) do
        []
      else
        {:error, message} -> [url: message]
      end
    end)
  end

  defp validate_https_url(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host} when is_binary(host) and host != "" -> :ok
      _uri -> {:error, "must be an HTTPS URL"}
    end
  end

  defp validate_https_url(_url), do: {:error, "must be an HTTPS URL"}

  defp validate_allowlisted_url(url) do
    HttpAllowlist.validate!(url, %{"http" => [url]})
    :ok
  rescue
    error ->
      message = Exception.message(error)

      if String.starts_with?(message, "Could not resolve hostname:") do
        :ok
      else
        {:error, "is not allowed: #{message}"}
      end
  end
end
