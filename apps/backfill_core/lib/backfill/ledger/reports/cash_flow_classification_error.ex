# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.CashFlowClassificationError do
  @moduledoc "A journal entry does not establish an unambiguous cash-flow classification."
  defexception [
    :entry_id,
    message:
      "Cash-flow classification needs review: the journal does not establish an unambiguous allocation of cash activity."
  ]
end
