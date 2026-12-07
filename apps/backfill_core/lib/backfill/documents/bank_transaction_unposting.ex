# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.BankTransactionUnposting do
  @moduledoc """
  Retired chronology-based bank unposting entrypoint.

  Exact unpost authority lives in the immutable BankTransactionMutationAttempt;
  callers must use `BankTransactionMutationService.unpost/3` so reversal, bank
  state, applications, and edge withdrawal share the target ResourceWriter
  transaction.
  """

  def tombstone_linked_documents(_transaction, _tenant_id),
    do: {:error, :bank_transaction_persisted_attempt_required}
end
