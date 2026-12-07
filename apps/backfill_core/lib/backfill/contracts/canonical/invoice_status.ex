# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.Canonical.InvoiceStatus do
  @moduledoc """
  Shared invoice status vocabularies.

  Canonical invoice payloads may carry both approval-style statuses and
  payment-state-style statuses, while list/UI filters intentionally expose only
  the persisted approval statuses.
  """

  @approval_values ~w(draft pending_approval approved rejected void)
  @canonical_values @approval_values ++ ~w(open paid partially_paid received)

  def approval_values, do: @approval_values
  def canonical_values, do: @canonical_values
end
