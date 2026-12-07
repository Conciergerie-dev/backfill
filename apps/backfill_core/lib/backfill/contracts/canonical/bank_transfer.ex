# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.BankTransfer do
  @moduledoc """
  Canonical contract for persisted bank transfer payloads.

  This contract models the canonical bank transfer shape emitted by
  `Backfill.Canonical.BankTransfer.to_map/1`. Downstream API, dataset, and
  export consumers should derive from this contract through projections instead
  of maintaining a separate flat transfer contract as a second authority.
  """

  use Backfill.Contracts.Schema

  contract do
    field(:id, :string, label: "Canonical ID")
    field(:source_id, :string, required: true, identity: true, label: "Source ID")
    field(:source_system, :string, required: true, label: "Source System")
    field(:connection_id, :string, identity: true, label: "Connection ID")
    field(:subsidiary_id, :string, label: "Subsidiary ID")
    field(:transfer_number, :string, label: "Transfer Number")
    field(:amount, :decimal, required: true, label: "Amount")
    field(:currency, :string, required: true, label: "Currency")
    field(:destination_amount, :decimal, label: "Destination Amount")
    field(:destination_currency, :string, label: "Destination Currency")
    field(:exchange_rate, :decimal, label: "Source-to-Destination Exchange Rate")
    field(:residual_account_id, :string, label: "FX or Fee Residual Account ID")

    field(:residual_type, :string,
      label: "Residual Type",
      enum: ~w(fx fee)
    )

    field(:transfer_date, :date, required: true, label: "Transfer Date")
    field(:memo, :string, label: "Memo")
    field(:from_account_id, :string, required: true, label: "From Account ID")
    field(:from_account_code, :string, label: "From Account Code")
    field(:to_account_id, :string, required: true, label: "To Account ID")
    field(:to_account_code, :string, label: "To Account Code")

    field(:status, :string,
      required: true,
      label: "Status",
      enum: ~w(draft approved void)
    )

    field(:approved_at, :datetime, label: "Approved At")
    field(:approved_by, :string, label: "Approved By")
    field(:dimensions, :map, composite: true, default: %{}, label: "Dimensions")
    field(:metadata, :map, composite: true, default: %{}, label: "Metadata")
  end
end
