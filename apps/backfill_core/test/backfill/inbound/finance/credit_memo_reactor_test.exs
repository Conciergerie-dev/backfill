# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.CreditMemoReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.Inbound.Finance.CreditMemoReactor
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.Finance.CreditMemo
  alias Backfill.TenantsFixtures
  alias Backfill.Test.TenantRecords
  alias Reactor

  require Ash.Query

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

    test "persists credit memo document and version", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "credit_memo"
      assert result.document_id != nil
      assert result.document_version_id != nil
      assert result.payload_hash != nil

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.document_type == "credit_memo"
    end

    test "is idempotent on identical payloads", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})
      assert {:ok, second} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id
      assert first.payload_hash == second.payload_hash

      # Only one version should exist
      versions =
        CanonicalVersion
        |> Ash.Query.filter(document_id == ^first.document_id)
        |> Ash.read!(tenant: tenant.id)

      assert length(versions) == 1
    end

    test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      # Update the total amount
      updated_params = Map.put(params, "total_amount", "200.00")

      assert {:ok, second} =
               Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: updated_params})

      # Same document, different version
      assert first.document_id == second.document_id
      refute first.document_version_id == second.document_version_id

      # Two versions should exist
      versions =
        CanonicalVersion
        |> Ash.Query.filter(document_id == ^first.document_id)
        |> Ash.read!(tenant: tenant.id)

      assert length(versions) == 2

      # Check versioning chain
      first_version = TenantRecords.get!(tenant.id, CanonicalVersion, first.document_version_id)
      second_version = TenantRecords.get!(tenant.id, CanonicalVersion, second.document_version_id)

      assert second_version.parent_version_id == first_version.id
      refute first_version.latest
      assert second_version.latest
    end

    test "returns validation errors for invalid payloads", %{tenant: tenant} do
      # Missing required fields
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing currency", %{
      tenant: tenant,
      connection: connection
    } do
      params = valid_payload(connection.id) |> Map.delete("currency")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "enqueues RunPoliciesWorker after persisting", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, result} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      # Check that a job was enqueued
      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == tenant.id
    end

    test "persists customer_id correctly when given a UUID", %{
      tenant: tenant,
      connection: connection
    } do
      # Create a real customer to reference
      {:ok, customer} =
        Backfill.Domains.Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cust_reactor_test",
              "name" => "Reactor Test Customer"
            }
          },
          tenant: tenant.id
        )

      params =
        valid_payload(connection.id)
        |> Map.put("customer_id", customer.id)

      assert {:ok, result} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      credit_memo = Ash.get!(CreditMemo, result.document_id, tenant: tenant.id)
      assert credit_memo.customer_id == customer.id
    end

    test "persists explicit approval status and accounting dates", %{
      tenant: tenant,
      connection: connection
    } do
      params =
        valid_payload(connection.id)
        |> Map.put("approval_status", "pending_approval")
        |> Map.put("document_date", "2026-04-10")
        |> Map.put("effective_date", "2026-04-15")

      assert {:ok, result} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      credit_memo = Ash.get!(CreditMemo, result.document_id, tenant: tenant.id)
      assert credit_memo.approval_status == :pending_approval
      assert credit_memo.application_status == :open
      assert credit_memo.document_date == ~D[2026-04-10]
      assert credit_memo.effective_date == ~D[2026-04-15]
    end

    test "defaults effective date from document date instead of application dates", %{
      tenant: tenant,
      connection: connection
    } do
      params =
        valid_payload(connection.id)
        |> Map.put("document_date", "2026-04-10")

      assert {:ok, result} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      credit_memo = Ash.get!(CreditMemo, result.document_id, tenant: tenant.id)
      assert credit_memo.document_date == ~D[2026-04-10]
      assert credit_memo.effective_date == ~D[2026-04-10]
    end

    test "resolves customer_id from name", %{
      tenant: tenant,
      connection: connection
    } do
      {:ok, customer} =
        Backfill.Domains.Finance.create_canonical_customer(
          %{
            tenant_id: tenant.id,
            canonical: %{
              "source_system" => "test",
              "source_id" => "cust_name_resolve",
              "name" => "Name Resolve Customer"
            }
          },
          tenant: tenant.id
        )

      params =
        valid_payload(connection.id)
        |> Map.put("customer_id", "Name Resolve Customer")

      assert {:ok, result} = Reactor.run(CreditMemoReactor, %{tenant: tenant, payload: params})

      credit_memo = Ash.get!(CreditMemo, result.document_id, tenant: tenant.id)
      assert credit_memo.customer_id == customer.id
    end
  end

  defp valid_payload(connection_id) do
    %{
      "memo_id" => "cm_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "status" => "open",
      "document_number" => "CM-001",
      # Use fixed timestamp for deterministic hashing
      "issued_at" => ~U[2025-01-01 12:00:00Z]
    }
  end
end
