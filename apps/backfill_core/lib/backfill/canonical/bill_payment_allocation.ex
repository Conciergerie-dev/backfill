# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.BillPaymentAllocation do
  @moduledoc false

  defstruct [
    :allocation_id,
    :bill_id,
    :amount,
    :allocated_on,
    :document_amount,
    :document_currency,
    :settlement_amount,
    :settlement_currency,
    :original_document_amount,
    :original_functional_carrying_amount,
    :previously_applied_document_amount,
    :previously_relieved_functional_amount,
    :historical_rate,
    :historical_rate_date,
    :historical_rate_source,
    :historical_rate_metadata,
    :operational_adjustments,
    :final_allocation
  ]
end
