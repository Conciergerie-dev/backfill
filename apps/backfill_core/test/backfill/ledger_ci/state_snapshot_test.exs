# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.StateSnapshotTest do
  use Backfill.DataCase, async: false

  alias Backfill.Domains.{Ledger, Workflow}
  alias Backfill.LedgerCI.StateSnapshot
  alias Backfill.Policies.Registry
  alias Backfill.Resources.CanonicalVersion

  import Backfill.FinanceFixtures
  import Backfill.TenantsFixtures

  test "preserves unclassified reversal lineage and treats zero unused sides correctly" do
    tenant = tenant_fixture(with_default_chart: true)
    Repo.put_tenant(tenant.id)
    [cash] = Ledger.get_account_by_slot!("cash", tenant: tenant.id, authorize?: false)
    [revenue] = Ledger.get_account_by_slot!("revenue", tenant: tenant.id, authorize?: false)

    {:ok, _tenant} =
      Backfill.Tenants.update_tenant(tenant, %{
        calculation_settings: %{
          "cash_flow_account_classifications" => %{cash.id => "operating"}
        }
      })

    original =
      Ledger.create_journal_entry!(
        entry_attrs(tenant.id, cash.id, revenue.id,
          lineage_kind: :manual_workflow,
          lineage_key: "manual:original"
        ),
        tenant: tenant.id,
        authorize?: false
      )

    {:ok, document} =
      create_canonical_invoice(
        %{
          tenant_id: tenant.id,
          source_system: "ledger_ci_test",
          source_id: "state-snapshot-reversal",
          document_type: "invoice",
          currency: "USD",
          total_amount: "100.00"
        },
        tenant: tenant.id
      )

    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    version =
      Repo.insert!(%CanonicalVersion{
        id: Ecto.UUID.generate(),
        tenant_id: tenant.id,
        document_id: document.id,
        document_type: "invoice",
        currency: "USD",
        total_amount: Decimal.new("100.00"),
        payload: %{"total_amount" => "100.00"},
        payload_hash: "state-snapshot-reversal",
        document_date: ~D[2026-07-18],
        recorded_at: now,
        status: :pending,
        latest: true,
        inserted_at: now,
        updated_at: now
      })

    run =
      Workflow.create_policy_run!(
        %{
          tenant_id: tenant.id,
          policy_id: Registry.invoice_to_journal_policy_id(),
          canonical_document_version_id: version.id,
          canonical_document_id: document.id,
          manifest_hash: String.duplicate("a", 64),
          posting_mode: :auto_post
        },
        tenant: tenant.id,
        authorize?: false
      )

    reversal =
      Ledger.create_journal_entry!(
        reversal_attrs(tenant.id, cash.id, revenue.id, original.id, run, version),
        tenant: tenant.id,
        authorize?: false
      )

    snapshot = StateSnapshot.capture(tenant.id)

    assert Enum.map(snapshot.entries, & &1.id) |> Enum.sort() ==
             Enum.sort([original.id, reversal.id])

    assert [control_point] = snapshot.accounting_equation_control_points
    assert Decimal.equal?(control_point.assets, 0)
    assert Decimal.equal?(control_point.liabilities, 0)
    assert Decimal.equal?(control_point.equity, 0)

    semantic_reversal =
      Enum.find(snapshot.state.financial_entries, &(&1.journal_entry_id == reversal.id))

    assert semantic_reversal.reversal_of.document_id == "manual:original"
    assert semantic_reversal.reversal_of.document_version_id == "manual:original"
    assert semantic_reversal.reversal_of.policy_id == "manual_workflow:manual:original"
    assert snapshot.state.accounts[cash.id].cash_flow_classification == :operating
    assert snapshot.state.accounts[cash.id].cash_flow_override?
    assert snapshot.state.accounts[revenue.id].cash_flow_classification == :exclude
    refute snapshot.state.accounts[revenue.id].cash_flow_override?
  end

  defp entry_attrs(tenant_id, cash_id, revenue_id, opts) do
    %{
      tenant_id: tenant_id,
      entry_date: ~D[2026-07-18],
      effective_date: ~D[2026-07-18],
      posting_period: "2026-07",
      status: :posted,
      approval_status: :approved,
      currency: "USD",
      functional_currency: "USD",
      primary_transaction_currency: "USD",
      lineage_kind: Keyword.fetch!(opts, :lineage_kind),
      lineage_key: Keyword.fetch!(opts, :lineage_key),
      lines: lines(tenant_id, cash_id, revenue_id, :original)
    }
  end

  defp reversal_attrs(tenant_id, cash_id, revenue_id, original_id, run, version) do
    %{
      tenant_id: tenant_id,
      entry_date: ~D[2026-07-18],
      effective_date: ~D[2026-07-18],
      posting_period: "2026-07",
      status: :posted,
      approval_status: :approved,
      reverses_entry_id: original_id,
      currency: "USD",
      functional_currency: "USD",
      primary_transaction_currency: "USD",
      policy_id: run.id,
      lineage_kind: :policy_run,
      lineage_key: "policy_run:#{run.id}",
      canonical_document_id: run.canonical_document_id,
      canonical_document_version_id: version.id,
      lines: lines(tenant_id, cash_id, revenue_id, :reversal)
    }
  end

  defp lines(tenant_id, cash_id, revenue_id, direction) do
    {cash_debit, cash_credit, revenue_debit, revenue_credit} =
      case direction do
        :original -> {"100.00", "0.00", "0.00", "100.00"}
        :reversal -> {"0.00", "100.00", "100.00", "0.00"}
      end

    [
      line(tenant_id, 1, cash_id, cash_debit, cash_credit),
      line(tenant_id, 2, revenue_id, revenue_debit, revenue_credit)
    ]
  end

  defp line(tenant_id, line_number, account_id, debit, credit) do
    %{
      tenant_id: tenant_id,
      line_number: line_number,
      account_id: account_id,
      debit_amount: nonzero_amount(debit),
      credit_amount: nonzero_amount(credit),
      transaction_currency: "USD",
      transaction_debit_amount: Decimal.new(debit),
      transaction_credit_amount: Decimal.new(credit),
      functional_currency: "USD",
      functional_debit_amount: Decimal.new(debit),
      functional_credit_amount: Decimal.new(credit)
    }
  end

  defp nonzero_amount("0.00"), do: nil
  defp nonzero_amount(amount), do: Decimal.new(amount)
end
