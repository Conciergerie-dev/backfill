# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.Account do
  @moduledoc """
  Canonical contract for persisted account payloads.
  """

  use Backfill.Contracts.Schema

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, label: "Source System")
    field(:connection_id, :string, identity: true, label: "Connection ID")
    field(:name, :string, required: true, label: "Name")
    field(:code, :string, label: "Code")

    field(:type, :string,
      required: true,
      label: "Type",
      enum: ~w(asset liability equity revenue expense)
    )

    field(:sub_type, :string, label: "Sub Type")
    field(:slot, :string, label: "Slot")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:normal_balance, :string, label: "Normal Balance", enum: ~w(debit credit))
    field(:parent_account_id, :string, label: "Parent Account ID")
    field(:description, :string, label: "Description")
    field(:active, :boolean, label: "Active")
    field(:currency, :string, label: "Currency")
    field(:metadata, :map, default: %{}, composite: true, label: "Metadata")
  end
end
