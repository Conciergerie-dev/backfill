# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.BankTransactionPostingWorkerTest do
  use ExUnit.Case, async: true

  alias Backfill.Workers.BankTransactionPostingWorker

  test "historical jobs without persisted authority are discarded" do
    for args <- [
          %{},
          %{"action" => "post_all_tenants"},
          %{"action" => "post_all_pending", "tenant_id" => Ecto.UUID.generate()},
          %{"transaction_id" => Ecto.UUID.generate(), "tenant_id" => Ecto.UUID.generate()}
        ] do
      assert {:discard, :bank_transaction_posting_job_authority_missing} =
               BankTransactionPostingWorker.perform(%Oban.Job{args: args})
    end
  end
end
