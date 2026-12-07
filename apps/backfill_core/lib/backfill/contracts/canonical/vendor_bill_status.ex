# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.VendorBillStatus do
  @moduledoc """
  Shared vendor bill status vocabularies.

  Canonical vendor bill payloads may carry upstream workflow/payment-state
  statuses, while list and filter surfaces intentionally expose the persisted
  approval status axis.
  """

  @approval_values ~w(draft pending_approval approved rejected void)
  @canonical_values @approval_values ++ ~w(open paid unpaid partially_paid overdue)

  def approval_values, do: @approval_values
  def canonical_values, do: @canonical_values
end
