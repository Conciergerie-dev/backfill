# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.BankTransactionRulesVendor do
  use Ecto.Migration

  @moduledoc "Fork: the vendor of the purchases a rule recognizes."

  def change do
    alter table(:finance_bank_transaction_rules) do
      add(:vendor_id, references(:finance_vendors, type: :uuid, on_delete: :nilify_all))
    end

    create(index(:finance_bank_transaction_rules, [:vendor_id]))
  end
end
