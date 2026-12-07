# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.BankTransfer do
  @moduledoc """
  Data contract for the Bank Transfer canonical object.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:transfer_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Transfer ID"
    )

    field(:transfer_number, :string, label: "Number", sortable: true)
    field(:amount, :decimal, required: true, label: "Amount", sortable: true)
    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:transfer_date, :date, required: true, label: "Date", sortable: true)
    field(:memo, :string, label: "Memo")
    field(:from_account_id, :string, required: true, label: "From Account ID")
    field(:from_account_code, :string, label: "From Account Code")
    field(:to_account_id, :string, required: true, label: "To Account ID")
    field(:to_account_code, :string, label: "To Account Code")
    field(:status, :string, label: "Status", sortable: true, enum: ~w(draft approved void))
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
  end
end
