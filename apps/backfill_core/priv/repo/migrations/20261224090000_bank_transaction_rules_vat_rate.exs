# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.BankTransactionRulesVatRate do
  use Ecto.Migration

  @moduledoc "Fork: the VAT rate included in the purchases a rule recognizes."

  def change do
    alter table(:finance_bank_transaction_rules) do
      add(:vat_rate, :decimal)
    end
  end
end
