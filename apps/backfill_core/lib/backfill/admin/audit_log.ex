# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Admin.AuditLog do
  @moduledoc """
  Ecto schema for admin audit logs. Append-only.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "admin_audit_logs" do
    field(:actor_id, :binary_id)
    field(:action, :string)
    field(:target_type, :string)
    field(:target_id, :string)
    field(:metadata, :map, default: %{})
    field(:ip_address, :string)
    field(:inserted_at, :utc_datetime_usec)
  end
end
