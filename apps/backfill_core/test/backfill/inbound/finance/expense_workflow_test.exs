# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ExpenseWorkflowTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures
  import Ecto.Query

  alias Ash
  alias Backfill.Inbound.Finance.ExpenseWorkflow
  alias Backfill.Resources.{CanonicalVersion, DocumentLine, QuarantineRecord}
  alias Backfill.Resources.Finance.Expense
  alias Backfill.Test.TenantRecords

  setup do
    tenant = tenant_fixture()

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "test_#{System.unique_integer([:positive])}",
          label: "Test Connection",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    %{tenant: tenant, connection: connection}
  end

  test "persists expense document and version", %{tenant: tenant, connection: connection} do
    params = %{"document_type" => "expense", "payload" => base_payload(connection.id)}

    assert {:ok, result} = ExpenseWorkflow.process(tenant, params)

    assert result.document_id
    assert result.document_version_id
    assert result.payload_hash

    version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
    assert version.latest

    lines =
      DocumentLine
      |> where([l], l.version_id == ^version.id)
      |> then(&TenantRecords.all(tenant.id, &1))

    assert length(lines) == 2
  end

  test "is idempotent when the payload hash matches", %{tenant: tenant, connection: connection} do
    params = %{"document_type" => "expense", "payload" => base_payload(connection.id)}

    assert {:ok, first} = ExpenseWorkflow.process(tenant, params)
    assert {:ok, second} = ExpenseWorkflow.process(tenant, params)

    assert first.document_id == second.document_id
    assert first.document_version_id == second.document_version_id

    assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
  end

  test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
    params = %{"document_type" => "expense", "payload" => base_payload(connection.id)}
    assert {:ok, first} = ExpenseWorkflow.process(tenant, params)

    updated = put_in(params, ["payload", "amount"], "200.00")
    assert {:ok, second} = ExpenseWorkflow.process(tenant, updated)

    refute first.document_version_id == second.document_version_id
    assert TenantRecords.count(tenant.id, CanonicalVersion) == 2
  end

  test "quarantines invalid payloads", %{tenant: tenant} do
    params = %{"document_type" => "expense", "payload" => %{}}

    assert {:error, {:invalid_payload, _errors, %{quarantine_id: quarantine_id}}} =
             ExpenseWorkflow.process(tenant, params)

    assert %QuarantineRecord{} = TenantRecords.get!(tenant.id, QuarantineRecord, quarantine_id)
  end

  describe "delete/2 reports whether it deleted or voided" do
    test "fails closed when the legacy helper would void a non-draft expense", %{
      tenant: tenant,
      connection: connection
    } do
      params = %{"document_type" => "expense", "payload" => base_payload(connection.id)}
      assert {:ok, created} = ExpenseWorkflow.process(tenant, params)

      expense = Ash.get!(Expense, created.document_id, tenant: tenant.id, authorize?: false)
      refute expense.approval_status == :draft

      assert {:error, error} = ExpenseWorkflow.delete(expense, tenant: tenant.id)
      assert Exception.message(error) =~ "authenticated_gl_tombstone_context_required"

      persisted = Ash.get!(Expense, expense.id, tenant: tenant.id, authorize?: false)
      assert persisted.approval_status == expense.approval_status
    end

    test "destroys a draft expense and reports :deleted", %{
      tenant: tenant,
      connection: connection
    } do
      payload = Map.put(base_payload(connection.id), "status", "draft")
      params = %{"document_type" => "expense", "payload" => payload}
      assert {:ok, created} = ExpenseWorkflow.process(tenant, params)

      expense = Ash.get!(Expense, created.document_id, tenant: tenant.id, authorize?: false)
      assert expense.approval_status == :draft

      assert {:ok, :deleted} = ExpenseWorkflow.delete(expense, tenant: tenant.id)
    end
  end

  defp base_payload(connection_id) do
    %{
      "expense_id" => "exp_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "amount" => "150.00",
      "currency" => "USD",
      "expense_date" => Date.to_iso8601(Date.utc_today()),
      "vendor_name" => "Office Supplies Co",
      "category" => "Office Supplies",
      "description" => "Monthly office supplies",
      "status" => "approved",
      "line_items" => [
        %{"amount" => "100.00", "description" => "Paper", "expense_account_id" => "acct-office"},
        %{"amount" => "50.00", "description" => "Pens", "expense_account_id" => "acct-office"}
      ]
    }
  end
end
