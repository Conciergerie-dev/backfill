# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.Test.DocumentPosting do
  @moduledoc "Journal assertions for documents saved and voided through authenticated LiveViews."

  import Ecto.Query
  import ExUnit.Assertions

  alias Backfill.Domains.Document
  alias Backfill.Resources.Finance.{JournalEntry, JournalEntryLine}
  alias Backfill.Test.TenantRecords
  alias Backfill.Testing.Provenance.ResourceConformance
  alias Backfill.Workers.RunPoliciesWorker

  def assert_post_and_reverse(version, {debit, credit, amount}, opts, void) do
    tenant_id = Keyword.fetch!(opts, :tenant)
    ResourceConformance.assert_exactly_once_effect!(tenant_id, version.id)

    original =
      TenantRecords.one!(
        tenant_id,
        where(JournalEntry, canonical_document_version_id: ^version.id)
      )

    assert original.status == :posted
    assert_accounts(tenant_id, original.id, debit, credit, amount)

    void.()
    {:ok, voided} = Document.get_latest_document_version(version.document_id, opts)
    assert voided.id != version.id

    job = %Oban.Job{
      args: %{
        "tenant_id" => tenant_id,
        "version_id" => voided.id,
        "mutation_id" => voided.mutation_id
      }
    }

    assert :ok = RunPoliciesWorker.perform(job)
    assert :ok = RunPoliciesWorker.perform(job)
    assert TenantRecords.get!(tenant_id, JournalEntry, original.id).status == :reversed
    reversal = TenantRecords.one!(tenant_id, where(JournalEntry, reverses_entry_id: ^original.id))
    assert reversal.status == :posted
    assert_accounts(tenant_id, reversal.id, credit, debit, amount)
  end

  defp assert_accounts(tenant_id, entry_id, debit_id, credit_id, amount) do
    lines = TenantRecords.all(tenant_id, where(JournalEntryLine, journal_entry_id: ^entry_id))
    assert length(lines) == 2
    debit = Enum.find(lines, &(&1.account_id == debit_id))
    credit = Enum.find(lines, &(&1.account_id == credit_id))
    assert Decimal.equal?(debit.debit_amount, amount)
    assert Decimal.equal?(debit.credit_amount || 0, 0)
    assert Decimal.equal?(credit.credit_amount, amount)
    assert Decimal.equal?(credit.debit_amount || 0, 0)
  end
end
