# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.BankAccount do
  @moduledoc """
  Data contract for the Bank Account canonical object.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:bank_account_id, :string,
      identity: true,
      source: :source_id,
      label: "Bank Account ID"
    )

    field(:institution_name, :string, label: "Institution")
    field(:name, :string, required: true, label: "Name", sortable: true)
    field(:mask, :string, label: "Mask")

    field(:account_type, :string,
      label: "Type",
      sortable: true,
      enum: ~w(checking savings credit_card money_market other)
    )

    field(:currency, :string, default: "USD", label: "Currency")
    field(:gl_account_id, :string, label: "GL Account ID")
    field(:gl_account_code, :string, label: "GL Account Code")
    field(:current_balance, :decimal, label: "Balance", sortable: true)
    field(:available_balance, :decimal, label: "Available Balance")
    field(:balance_as_of, :datetime, label: "Balance As Of", sortable: true)
    field(:status, :string, label: "Status", sortable: true, enum: ~w(active inactive closed))
    field(:last_import_at, :datetime, label: "Last Import")
    field(:last_transaction_date, :date, label: "Last Transaction Date")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
  end
end
