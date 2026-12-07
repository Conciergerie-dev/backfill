# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.ExpenseReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.Inbound.Finance.ExpenseReactor
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.Expense
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Reactor

  describe "Reactor.run/2" do
    setup do
      tenant = TenantsFixtures.tenant_fixture()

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

    test "persists document and version", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "finance.expense"
      assert result.document_id
      assert result.document_version_id
      assert result.payload_hash

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.payload_hash == result.payload_hash
    end

    test "persists explicit approval status and normalized accounting dates", %{
      tenant: tenant,
      connection: connection
    } do
      params =
        connection.id
        |> valid_payload()
        |> Map.merge(%{
          "approval_status" => "pending_approval",
          "document_date" => "2026-04-02",
          "effective_date" => "2026-04-03",
          "expense_date" => "2026-04-01"
        })

      assert {:ok, result} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})

      document = Ash.get!(Expense, result.document_id, tenant: tenant.id)
      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)

      assert document.approval_status == :pending_approval
      assert document.document_date == ~D[2026-04-02]
      assert document.effective_date == ~D[2026-04-03]
      assert document.expense_date == ~D[2026-04-01]
      assert version.payload["approval_status"] == "pending_approval"
      assert version.payload["document_date"] == "2026-04-02"
      assert version.payload["effective_date"] == "2026-04-03"
      assert version.payload["expense_date"] == "2026-04-01"
    end

    test "persists document-level 1099 fields", %{tenant: tenant, connection: connection} do
      params =
        connection.id
        |> valid_payload()
        |> Map.merge(%{"is_1099_eligible" => true, "form_1099_type" => "1099-MISC"})

      assert {:ok, result} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})

      document = Ash.get!(Expense, result.document_id, tenant: tenant.id)
      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)

      assert document.is_1099_eligible
      assert document.form_1099_type == "1099-MISC"
      assert version.payload["is_1099_eligible"] == true
      assert version.payload["form_1099_type"] == "1099-MISC"
    end

    test "is idempotent on identical payloads", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})
      assert {:ok, second} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})

      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id

      assert TenantRecords.count(tenant.id, CanonicalVersion) == 1
    end

    test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})

      updated_params = Map.put(params, "amount", "200.00")

      assert {:ok, second} =
               Reactor.run(ExpenseReactor, %{tenant: tenant, payload: updated_params})

      # Same document, different version
      assert first.document_id == second.document_id
      assert first.document_version_id != second.document_version_id

      assert TenantRecords.count(tenant.id, CanonicalVersion) == 2
    end

    test "returns validation errors for invalid payloads", %{tenant: tenant} do
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(ExpenseReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "handles payload with minimal required fields", %{tenant: tenant} do
      params = %{
        "expense_id" => "exp_minimal_#{System.unique_integer()}",
        "amount" => "50.00",
        "currency" => tenant.functional_currency,
        "expense_date" => "2026-01-15"
      }

      assert {:ok, result} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "finance.expense"
      assert result.document_id
    end

    test "enqueues RunPoliciesWorker after persisting", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})

      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == tenant.id
    end

    test "persists version parent chain correctly", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(ExpenseReactor, %{tenant: tenant, payload: params})

      updated_params = Map.put(params, "amount", "200.00")

      assert {:ok, second} =
               Reactor.run(ExpenseReactor, %{tenant: tenant, payload: updated_params})

      first_version = TenantRecords.get!(tenant.id, CanonicalVersion, first.document_version_id)
      second_version = TenantRecords.get!(tenant.id, CanonicalVersion, second.document_version_id)

      assert second_version.parent_version_id == first_version.id
      refute first_version.latest
      assert second_version.latest
    end
  end

  defp valid_payload(connection_id) do
    %{
      "expense_id" => "exp_#{System.unique_integer()}",
      "connection_id" => connection_id,
      "amount" => "150.00",
      "currency" => "USD",
      "expense_date" => Date.to_iso8601(Date.utc_today()),
      "vendor_name" => "Office Supplies Co",
      "category" => "Office Supplies",
      "description" => "Monthly office supplies",
      "status" => "approved"
    }
  end
end
