# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ApiClients.IdempotencyRecord do
  @moduledoc """
  Stores API idempotency key results for replaying retried POST requests.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @statuses ~w(in_progress completed)

  schema "api_idempotency_records" do
    field(:tenant_id, :binary_id)
    field(:api_client_id, :binary_id)
    field(:key_hash, :binary)
    field(:key_prefix, :string)
    field(:request_hash, :binary)
    field(:method, :string)
    field(:path, :string)
    field(:query_string, :string)
    field(:status, :string, default: "in_progress")
    field(:response_status, :integer)
    field(:response_body, :binary)
    field(:response_hash, :binary)
    field(:response_headers, :map, default: %{})
    field(:expires_at, :utc_datetime_usec)

    timestamps(type: :utc_datetime_usec)
  end

  def changeset(record, attrs) do
    record
    |> cast(attrs, [
      :tenant_id,
      :api_client_id,
      :key_hash,
      :key_prefix,
      :request_hash,
      :method,
      :path,
      :query_string,
      :status,
      :response_status,
      :response_body,
      :response_hash,
      :response_headers,
      :expires_at
    ])
    |> validate_required([
      :tenant_id,
      :api_client_id,
      :key_hash,
      :key_prefix,
      :request_hash,
      :method,
      :path,
      :status,
      :expires_at
    ])
    |> validate_inclusion(:status, @statuses)
    |> unique_constraint(:key_hash, name: :api_idempotency_records_key_index)
  end
end
