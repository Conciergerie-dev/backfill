# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.BankTransactionRepostTest do
  use ExUnit.Case, async: true

  alias Backfill.Inbound.Finance.BankTransactionRepost

  test "chronology-based preview and repost helpers fail closed" do
    tenant = %{id: Ecto.UUID.generate()}
    error = {:error, :bank_transaction_repost_authenticated_command_required}

    assert BankTransactionRepost.preview_repost(tenant) == error
    assert BankTransactionRepost.repost_for_linked_documents(tenant) == error
    assert BankTransactionRepost.create_linked_documents_only(tenant) == error
  end
end
