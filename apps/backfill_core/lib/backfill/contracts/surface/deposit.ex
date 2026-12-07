# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Surface.Deposit do
  @moduledoc """
  Data contract for the Deposit canonical object.
  """
  use Backfill.Contracts.Schema

  contract do
    field(:deposit_id, :string,
      required: true,
      identity: true,
      source: :source_id,
      label: "Deposit ID"
    )

    field(:document_number, :string, label: "Number", sortable: true)
    field(:status, :string, label: "Status", sortable: true, enum: ~w(pending deposited void))
    field(:currency, :string, required: true, default: "USD", label: "Currency")
    field(:total_amount, :decimal, required: true, label: "Total", sortable: true)
    field(:deposit_date, :date, required: true, label: "Date", sortable: true)
    field(:memo, :string, label: "Memo")
    field(:deposit_to_account_id, :string, label: "Deposit To Account")
    field(:source_system, :string, system: true, label: "Source")
    field(:metadata, :map, default: %{})
  end
end
