# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.Account do
  @moduledoc """
  Data contract for the Account (Chart of Accounts) canonical object.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:account_id, :string, identity: true, source: :source_id, label: "Account ID")
    field(:name, :string, required: true, label: "Name", sortable: true)
    field(:code, :string, label: "Code", sortable: true)

    field(:type, :string,
      required: true,
      label: "Type",
      sortable: true,
      enum: ~w(asset liability equity revenue expense)
    )

    field(:sub_type, :string, label: "Sub Type")
    field(:slot, :string, label: "Slot")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:description, :string, label: "Description")
    field(:active, :boolean, default: true, label: "Active")
    field(:parent_name, :string, label: "Parent")
    field(:source_system, :string, system: true, label: "Source")
  end
end
