# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.BankTransactionRepost do
  @moduledoc """
  Retired chronology-based repost/backfill surface.

  Repost cannot reconstruct actor intent, exact selected target, account reads,
  or an accepted prior attempt from amount/type/date content. Operators must
  issue a new authenticated posting command through
  `BankTransactionMutationService`.
  """

  def preview_repost(_tenant, _opts \\ []),
    do: {:error, :bank_transaction_repost_authenticated_command_required}

  def repost_for_linked_documents(_tenant, _opts \\ []),
    do: {:error, :bank_transaction_repost_authenticated_command_required}

  def create_linked_documents_only(_tenant, _opts \\ []),
    do: {:error, :bank_transaction_repost_authenticated_command_required}
end
