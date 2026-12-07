# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.BankTransactionReactorTest do
  use ExUnit.Case, async: true

  alias Backfill.Inbound.Finance.BankTransactionReactor

  test "context-free reactor execution is retired" do
    assert {:error, :bank_transaction_authenticated_command_required} =
             BankTransactionReactor.run(%{})
  end

  test "facade contains no heuristic pairing or direct linked-document writer" do
    source = File.read!("lib/backfill/inbound/finance/bank_transaction_reactor.ex")

    refute source =~ "TransferDetector"
    refute source =~ "CreditCardPaymentDetector"
    refute source =~ "LinkedDocumentFactory.create_for_transaction"
    assert source =~ "BankTransactionMutationService.post"
    assert source =~ "BankTransactionMutationService.post_batch"
  end
end
