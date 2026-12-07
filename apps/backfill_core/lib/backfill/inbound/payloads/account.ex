# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Account do
  @moduledoc """
  Embedded schema for validating inbound account payloads from external systems.

  Validates chart of accounts data including account ID, name, type, and code.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :account_id,
      :source_id,
      :connection_id,
      :source_system,
      :name,
      :code,
      :type,
      :sub_type,
      :slot,
      :subsidiary_id,
      :normal_balance,
      :parent_account_id,
      :description,
      :active,
      :currency,
      :metadata
    ],
    required: [:account_id, :name],
    default_source_from: :account_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:account_id, :string)
    field(:source_id, :string)
    field(:connection_id, :string)
    field(:source_system, :string)
    field(:name, :string)
    field(:code, :string)
    field(:type, :string)
    field(:sub_type, :string)
    field(:slot, :string)
    field(:subsidiary_id, :string)
    field(:normal_balance, :string)
    field(:parent_account_id, :string)
    field(:description, :string)
    field(:active, :boolean, default: true)
    field(:currency, :string)
    field(:metadata, :map)
  end
end
