# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Payloads.Customer do
  @moduledoc """
  Validates incoming customer payloads.
  """
  use Ecto.Schema

  use Backfill.Inbound.Payloads.Base,
    cast: [
      :id,
      :customer_id,
      :connection_id,
      :source_id,
      :source_system,
      :name,
      :email,
      :phone,
      :currency,
      :company_name,
      :description,
      :credit_limit,
      :sales_rep_id,
      :price_level_id,
      :category_ids,
      :address,
      :tax_ids,
      :metadata
    ],
    required: [:customer_id, :name],
    default_source_from: :customer_id

  @primary_key false
  embedded_schema do
    field(:id, :string)
    field(:customer_id, :string)
    field(:connection_id, :string)
    field(:source_id, :string)
    field(:source_system, :string)
    field(:name, :string)
    field(:email, :string)
    field(:phone, :string)
    field(:currency, :string)
    field(:company_name, :string)
    field(:description, :string)
    field(:credit_limit, :decimal)
    field(:sales_rep_id, :string)
    field(:price_level_id, :string)
    field(:category_ids, {:array, :string}, default: [])
    field(:address, :map)
    field(:tax_ids, {:array, :map})
    field(:metadata, :map, default: %{})
  end
end
