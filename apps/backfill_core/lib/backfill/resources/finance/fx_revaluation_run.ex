# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.FxRevaluationRun do
  @moduledoc "Tenant-scoped, idempotent period-end monetary exposure revaluation."

  use Ash.Resource,
    domain: Backfill.Domains.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, read: "finance:read", write: "ledger:write"

  postgres do
    table("finance_fx_revaluation_runs")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id, writable?: true)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:request_id, :uuid)
    attribute(:occurrence_key, :string)
    attribute(:authority_digest, :string)
    attribute(:source_evidence, :map)
    attribute(:generated_entry_digest, :string)
    attribute(:reversal_evidence_digest, :string)
    attribute(:reversal_result_digest, :string)
    attribute(:period_end, :date, allow_nil?: false)
    attribute(:account_id, :uuid, allow_nil?: false)
    attribute(:exposure_reference, :string, allow_nil?: false)
    attribute(:transaction_currency, :string, allow_nil?: false)
    attribute(:functional_currency, :string, allow_nil?: false)
    attribute(:policy_version, :integer, allow_nil?: false, default: 1)
    attribute(:native_balance, :decimal, allow_nil?: false)
    attribute(:functional_carrying_amount, :decimal, allow_nil?: false)
    attribute(:closing_rate, :decimal, allow_nil?: false)
    attribute(:closing_rate_date, :date, allow_nil?: false)
    attribute(:closing_rate_source, :string, allow_nil?: false)
    attribute(:closing_rate_metadata, :map, allow_nil?: false, default: %{})
    attribute(:remeasured_functional_amount, :decimal, allow_nil?: false)
    attribute(:adjustment_amount, :decimal, allow_nil?: false)

    attribute :exposure_type, :atom do
      constraints(one_of: [:accounts_receivable, :accounts_payable, :bank])
      allow_nil?(false)
    end

    attribute :status, :atom do
      constraints(one_of: [:previewed, :pending_approval, :posted, :reversed, :blocked])
      allow_nil?(false)
      default(:previewed)
    end

    attribute(:canonical_document_version_id, :uuid)
    attribute(:journal_entry_id, :uuid)
    attribute(:reversal_journal_entry_id, :uuid)
    attribute(:reversal_date, :date)
    attribute(:error, :map)
    attribute(:metadata, :map, allow_nil?: false, default: %{})
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:idempotency_key, [
      :tenant_id,
      :period_end,
      :account_id,
      :exposure_reference,
      :transaction_currency,
      :policy_version
    ])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id,
      define_attribute?: false
    )

    belongs_to(:request, Backfill.Resources.Finance.FxRevaluationRequest,
      attribute_type: :uuid,
      source_attribute: :request_id,
      define_attribute?: false
    )

    belongs_to(:account, Backfill.Resources.Finance.Account,
      attribute_type: :uuid,
      source_attribute: :account_id,
      define_attribute?: false
    )

    belongs_to(:canonical_document_version, Backfill.Resources.CanonicalVersion,
      attribute_type: :uuid,
      source_attribute: :canonical_document_version_id,
      define_attribute?: false
    )

    belongs_to(:journal_entry, Backfill.Resources.Finance.JournalEntry,
      attribute_type: :uuid,
      source_attribute: :journal_entry_id,
      define_attribute?: false
    )
  end

  actions do
    defaults([:read])

    create :upsert do
      primary?(true)
      upsert?(true)
      upsert_identity(:idempotency_key)

      upsert_fields([
        :request_id,
        :occurrence_key,
        :authority_digest,
        :source_evidence,
        :generated_entry_digest,
        :native_balance,
        :functional_carrying_amount,
        :closing_rate,
        :closing_rate_date,
        :closing_rate_source,
        :closing_rate_metadata,
        :remeasured_functional_amount,
        :adjustment_amount,
        :exposure_type,
        :error,
        :metadata,
        :updated_at
      ])

      accept([
        :id,
        :tenant_id,
        :request_id,
        :occurrence_key,
        :authority_digest,
        :source_evidence,
        :generated_entry_digest,
        :period_end,
        :account_id,
        :exposure_reference,
        :transaction_currency,
        :functional_currency,
        :policy_version,
        :native_balance,
        :functional_carrying_amount,
        :closing_rate,
        :closing_rate_date,
        :closing_rate_source,
        :closing_rate_metadata,
        :remeasured_functional_amount,
        :adjustment_amount,
        :exposure_type,
        :status,
        :error,
        :metadata
      ])

      change(
        {Backfill.Money.Changes.NormalizeCurrencyFields,
         fields: [:transaction_currency, :functional_currency]}
      )
    end

    update :mark_posted do
      require_atomic?(false)

      accept([
        :canonical_document_version_id,
        :journal_entry_id,
        :reversal_date,
        :reversal_evidence_digest,
        :metadata
      ])

      change(set_attribute(:status, :posted))
      change(set_attribute(:error, nil))
    end

    update :mark_pending_approval do
      require_atomic?(false)

      accept([
        :canonical_document_version_id,
        :journal_entry_id,
        :reversal_date,
        :metadata
      ])

      change(set_attribute(:status, :pending_approval))
      change(set_attribute(:error, nil))
    end

    update :mark_reversed do
      require_atomic?(false)
      accept([:reversal_journal_entry_id, :reversal_result_digest])
      change(set_attribute(:status, :reversed))
    end

    update :mark_blocked do
      require_atomic?(false)
      accept([:error])
      change(set_attribute(:status, :blocked))
    end
  end
end
