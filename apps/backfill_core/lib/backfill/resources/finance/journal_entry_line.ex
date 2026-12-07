# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.JournalEntryLine do
  @moduledoc """
  Ash resource for journal entry line items (debits/credits).
  """
  use Ash.Resource,
    domain: Backfill.Domains.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "finance:read", write: "ledger:write"

  alias Backfill.Resources.Finance.Changes.ResolveAccountId

  postgres do
    table("finance_journal_entry_lines")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:journal_entry_id, :uuid, allow_nil?: false)
    attribute(:line_number, :integer, allow_nil?: false)

    # Account reference - we store both UUID and code:
    # - account_id: FK for referential integrity, follows account if renamed
    # - account_code: Optional snapshot of the code at posting time for audit trail
    #                 (account codes are optional in QBO and can change)
    attribute(:account_id, :uuid, allow_nil?: false)
    attribute(:account_code, :string, allow_nil?: true)

    attribute(:debit_amount, :decimal)
    attribute(:credit_amount, :decimal)
    attribute(:transaction_currency, :string)
    attribute(:transaction_debit_amount, :decimal)
    attribute(:transaction_credit_amount, :decimal)
    attribute(:functional_currency, :string)
    attribute(:functional_debit_amount, :decimal)
    attribute(:functional_credit_amount, :decimal)
    attribute(:exchange_rate, :decimal)
    attribute(:exchange_rate_date, :date)
    attribute(:exchange_rate_source, :string)
    attribute(:exchange_rate_metadata, :map)

    attribute :valuation_basis, :atom do
      constraints(one_of: [:current, :historical, :closing, :functional_residual])
    end

    attribute(:class_id, :uuid)
    attribute(:location_id, :uuid)
    attribute(:source_version_id, :uuid)
    attribute(:source_line_id, :string)
    attribute(:dimensions, :map, default: %{})
    attribute(:metadata, :map, default: %{}, allow_nil?: false)
    attribute(:memo, :string)
    timestamps(type: :utc_datetime_usec)
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to(:journal_entry, Backfill.Resources.Finance.JournalEntry,
      attribute_type: :uuid,
      source_attribute: :journal_entry_id
    )

    belongs_to(:source_version, Backfill.Resources.CanonicalVersion,
      attribute_type: :uuid,
      source_attribute: :source_version_id
    )

    belongs_to :account, Backfill.Resources.Finance.Account do
      attribute_type(:uuid)
      source_attribute(:account_id)
      allow_nil?(false)
    end
  end

  actions do
    defaults([:read, :update, :destroy])

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :journal_entry_id,
        :line_number,
        :account_id,
        :account_code,
        :debit_amount,
        :credit_amount,
        :transaction_currency,
        :transaction_debit_amount,
        :transaction_credit_amount,
        :functional_currency,
        :functional_debit_amount,
        :functional_credit_amount,
        :exchange_rate,
        :exchange_rate_date,
        :exchange_rate_source,
        :exchange_rate_metadata,
        :valuation_basis,
        :class_id,
        :location_id,
        :source_version_id,
        :source_line_id,
        :dimensions,
        :metadata,
        :memo
      ])

      # Auto-resolve account_id from account_code if not provided
      change(ResolveAccountId)

      change(
        {Backfill.Money.Changes.NormalizeCurrencyFields,
         fields: [:transaction_currency, :functional_currency]}
      )
    end
  end
end
