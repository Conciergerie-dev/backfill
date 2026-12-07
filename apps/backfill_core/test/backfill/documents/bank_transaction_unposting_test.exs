# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.BankTransactionUnpostingTest do
  use ExUnit.Case, async: true

  alias Backfill.Documents.BankTransactionUnposting

  test "legacy unpost projection cannot rediscover a target from type or chronology" do
    assert {:error, :bank_transaction_persisted_attempt_required} =
             BankTransactionUnposting.tombstone_linked_documents(%{}, Ecto.UUID.generate())

    source = File.read!("lib/backfill/documents/bank_transaction_unposting.ex")
    refute source =~ "document_type_for"
    refute source =~ "LinkedDocumentFactory"
    assert source =~ "immutable BankTransactionMutationAttempt"
  end
end
