# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.BankTransactionPostingWorker do
  @moduledoc """
  Retired pre-provenance background posting worker.

  There is no production enqueue or Oban schedule for this worker. Historical
  queued jobs are discarded because their args do not authenticate an exact
  BankTransaction head, account read set, selected target, or immutable command
  identity. A future job host must persist that authority before it may call
  `BankTransactionMutationService`.
  """

  use Oban.Worker,
    queue: :ledger,
    max_attempts: 1,
    priority: 3,
    tags: ["ledger"]

  @impl Oban.Worker
  def perform(%Oban.Job{}), do: {:discard, :bank_transaction_posting_job_authority_missing}
end
