# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Support.AttributeContract do
  use Backfill.Contracts.Schema

  @string_type :string

  @line_type array_of(
               object do
                 prop(:description, @string_type, required: true, label: "Description")
                 prop(:amount, :decimal, required: true, label: "Amount")
               end
             )

  contract do
    field(:invoice_id, @string_type, required: true, label: "Invoice ID")
    field(:lines, @line_type, required: true, label: "Lines")
  end
end
