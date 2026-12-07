# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.BankTransactionReactor do
  @moduledoc """
  Compatibility facade for authenticated bank posting commands.

  Bank posting is not itself a canonical resource root. The selected registered
  Expense, Deposit, BankTransfer, Payment, or BillPayment workflow is the root,
  while `BankTransactionMutationCompanion` commits the bank projection atomically.

  The former amount/date/text transfer detectors and direct
  `LinkedDocumentFactory` writers are intentionally absent. Suggestion code may
  still score candidates for display, but it cannot invoke this facade without
  authenticated command authority.
  """

  alias Backfill.Finance.BankTransactionMutationService
  alias Backfill.Resources.Finance.BankTransaction

  @doc "Posts one explicitly categorized transaction with authenticated actor authority."
  def post(%BankTransaction{} = transaction, tenant, opts \\ []) do
    with {:ok, result} <- BankTransactionMutationService.post(transaction, tenant, opts) do
      {:ok,
       %{
         bank_transaction: result.bank_transaction,
         linked_document: Map.get(result, :linked_document),
         mutation_group_id: result.mutation_group_id,
         mutation_id: result.mutation_id,
         version_id: result.version_id
       }}
    end
  end

  @doc "Posts a caller-ordered batch and rejects duplicate or changed item order authority."
  def post_batch(transactions, tenant, opts \\ []) when is_list(transactions) do
    BankTransactionMutationService.post_batch(transactions, tenant, opts)
  end

  @doc "The legacy context-free Ash Reactor entry is retired."
  def run(_inputs, _opts \\ []), do: {:error, :bank_transaction_authenticated_command_required}
end
