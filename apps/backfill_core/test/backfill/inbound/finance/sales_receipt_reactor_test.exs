# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.SalesReceiptReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Ash
  alias Backfill.Inbound.Finance.SalesReceiptReactor
  alias Backfill.Resources.{CanonicalVersion, DocumentLine, Finance.SalesReceipt}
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

      assert {:ok, result} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      assert result.document_type == "sales_receipt"
      assert result.document_id != nil
      assert result.document_version_id != nil
      assert result.payload_hash != nil

      version = TenantRecords.get!(tenant.id, CanonicalVersion, result.document_version_id)
      assert version.latest
      assert version.document_type == "sales_receipt"
      refute Map.has_key?(version.payload, "totals")

      sales_receipt =
        Ash.get!(SalesReceipt, result.document_id, tenant: tenant.id, authorize?: false)

      assert sales_receipt.subtotal == Decimal.new("100.00")
      assert sales_receipt.tax_amount == Decimal.new("0")
      assert sales_receipt.discount_amount == Decimal.new("0")
    end

    test "is idempotent on identical payloads", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      assert {:ok, second} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id
      assert first.payload_hash == second.payload_hash

      assert TenantRecords.count(
               tenant.id,
               where(CanonicalVersion, document_id: ^first.document_id)
             ) == 1
    end

    test "creates new version when payload changes", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id)

      assert {:ok, first} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      updated_params = Map.put(params, "total_amount", "200.00")

      assert {:ok, second} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: updated_params})

      assert first.document_id == second.document_id
      refute first.document_version_id == second.document_version_id

      assert TenantRecords.count(
               tenant.id,
               where(CanonicalVersion, document_id: ^first.document_id)
             ) == 2

      first_version = TenantRecords.get!(tenant.id, CanonicalVersion, first.document_version_id)
      second_version = TenantRecords.get!(tenant.id, CanonicalVersion, second.document_version_id)

      assert second_version.parent_version_id == first_version.id
      refute first_version.latest
      assert second_version.latest
    end

    test "returns validation errors for empty payload", %{tenant: tenant} do
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "rejects caller-authored legacy totals", %{tenant: tenant, connection: connection} do
      params =
        valid_payload(connection.id)
        |> Map.put("totals", %{"subtotal" => "100.00", "tax" => "0.00", "total" => "100.00"})

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{
                 error:
                   {:invalid_payload,
                    %{totals: ["totals are computed by Backfill and cannot be set by the caller"]}}
               } ->
                 true

               _ ->
                 false
             end)
    end

    test "enqueues RunPoliciesWorker after persisting", %{
      tenant: tenant,
      connection: connection
    } do
      params = valid_payload(connection.id)

      assert {:ok, result} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == tenant.id
    end

    test "persists explicit approval status and accounting dates", %{
      tenant: tenant,
      connection: connection
    } do
      revenue_account_id = Ash.UUID.generate()

      params =
        valid_payload(connection.id)
        |> Map.put("approval_status", "pending_approval")
        |> Map.put("document_date", "2026-04-10")
        |> Map.put("effective_date", "2026-04-15")
        |> Map.put("receipt_date", "2026-04-01")
        |> Map.put("revenue_account_id", revenue_account_id)

      assert {:ok, result} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      sales_receipt =
        Ash.get!(SalesReceipt, result.document_id, tenant: tenant.id, authorize?: false)

      assert sales_receipt.approval_status == :pending_approval
      assert sales_receipt.document_date == ~D[2026-04-10]
      assert sales_receipt.effective_date == ~D[2026-04-15]
      assert sales_receipt.receipt_date == ~D[2026-04-01]
      assert sales_receipt.revenue_account_id == revenue_account_id
    end

    test "defaults effective date from document date", %{
      tenant: tenant,
      connection: connection
    } do
      params =
        valid_payload(connection.id)
        |> Map.put("document_date", "2026-04-10")
        |> Map.put("receipt_date", "2026-04-01")

      assert {:ok, result} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      sales_receipt =
        Ash.get!(SalesReceipt, result.document_id, tenant: tenant.id, authorize?: false)

      assert sales_receipt.document_date == ~D[2026-04-10]
      assert sales_receipt.effective_date == ~D[2026-04-10]
    end

    test "persists zero document lines", %{tenant: tenant, connection: connection} do
      params = valid_payload(connection.id) |> Map.delete("line_items")

      assert {:ok, result} =
               Reactor.run(SalesReceiptReactor, %{tenant: tenant, payload: params})

      lines =
        DocumentLine
        |> where([l], l.version_id == ^result.document_version_id)
        |> then(&TenantRecords.all(tenant.id, &1))

      assert lines == []
    end
  end

  defp valid_payload(connection_id) do
    %{
      "receipt_id" => "sr_#{System.unique_integer()}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "line_items" => [
        %{
          "line_type" => "service",
          "description" => "Consulting",
          "amount" => "100.00",
          "quantity" => "1",
          "unit_amount" => "100.00"
        }
      ],
      # Use a fixed date for deterministic hashing in idempotency tests
      "receipt_date" => "2025-01-01"
    }
  end
end
