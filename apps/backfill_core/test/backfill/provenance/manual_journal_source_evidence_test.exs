# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ManualJournalSourceEvidenceTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.Inbox
  alias Backfill.Provenance.ManualJournalSourceEvidence
  alias Backfill.TenantsFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture()

    transaction = %{
      "amount" => "42.00",
      "currency" => "USD",
      "date" => "2026-07-01",
      "description" => "Exact imported row",
      "type" => "debit"
    }

    {:ok, task} =
      Inbox.create_task(
        %{
          tenant_id: tenant.id,
          task_type: :document_review,
          status: :open,
          priority: :normal,
          title: "Review bank statement",
          source_type: "upload",
          source_id: Ecto.UUID.generate(),
          metadata: %{
            "filename" => "statement.pdf",
            "transactions" => [transaction],
            "upload_id" => Ecto.UUID.generate()
          }
        },
        tenant: tenant.id,
        authorize?: false
      )

    source_id = "bank-statement-#{task.id}-0"
    debit_id = Ecto.UUID.generate()
    credit_id = Ecto.UUID.generate()

    evidence =
      ManualJournalSourceEvidence.build(task, transaction, 0, %{
        bank_account_id: credit_id,
        credit_account_id: credit_id,
        debit_account_id: debit_id,
        source_id: source_id,
        source_system: "bank_statement_import"
      })

    payload = %{
      "source_id" => source_id,
      "source_system" => "bank_statement_import",
      "metadata" => %{"statement_transaction" => transaction},
      "lines" => [
        %{"account_id" => debit_id, "debit_amount" => "42.00"},
        %{"account_id" => credit_id, "credit_amount" => "42.00"}
      ]
    }

    %{evidence: evidence, payload: payload, task: task, tenant: tenant, transaction: transaction}
  end

  test "authenticates the exact task row, transaction ordinal, target, and account binding",
       context do
    assert {:ok, evidence} =
             authenticate(
               context.tenant.id,
               context.evidence,
               context.payload
             )

    assert evidence["task_id"] == context.task.id
    assert evidence["transaction_index"] == 0
  end

  test "amount, memo, date, chronology, and expected-base similarity cannot replace evidence",
       context do
    similar =
      context.payload
      |> put_in(["metadata", "statement_transaction", "description"], "Exact imported row")
      |> put_in(["metadata", "statement_transaction", "amount"], "42.00")
      |> put_in(["metadata", "statement_transaction", "date"], "2026-07-01")
      |> Map.put("expected_base_version_id", Ecto.UUID.generate())
      |> Map.put("source_id", "lookalike-row")

    assert {:error, :manual_journal_source_evidence_changed} =
             authenticate(
               context.tenant.id,
               context.evidence,
               similar
             )
  end

  test "cross-tenant and tampered transaction evidence fail closed", context do
    other = TenantsFixtures.tenant_fixture()

    assert {:error, :manual_journal_source_evidence_changed} =
             authenticate(other.id, context.evidence, context.payload)

    tampered = put_in(context.payload, ["metadata", "statement_transaction", "amount"], "41.99")

    assert {:error, :manual_journal_source_evidence_changed} =
             authenticate(
               context.tenant.id,
               context.evidence,
               tampered
             )
  end

  defp authenticate(tenant_id, evidence, payload) do
    Repo.with_tenant(tenant_id, fn ->
      ManualJournalSourceEvidence.authenticate(tenant_id, evidence, payload)
    end)
  end
end
