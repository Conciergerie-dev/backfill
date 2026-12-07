# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.DepositReactorTest do
  use Backfill.DataCase, async: true
  use Oban.Testing, repo: Backfill.Repo

  import Ecto.Query

  alias Ash
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.DepositReactor
  alias Backfill.Resources.{CanonicalVersion, DocumentLine}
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

      deposit_account = account!(tenant, "bank", "asset", "bank")
      line_account = account!(tenant, "revenue", "revenue", "sales")

      %{
        tenant: tenant,
        connection: connection,
        deposit_account: deposit_account,
        line_account: line_account
      }
    end

    test "persists document and version", context do
      params = valid_payload(context.connection.id, context.deposit_account.id)

      assert {:ok, result} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: params})

      assert result.document_type == "finance.deposit"
      assert result.document_id != nil
      assert result.document_version_id != nil
      assert result.payload_hash != nil

      version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, result.document_version_id)

      assert version.latest
    end

    test "is idempotent on identical payloads", context do
      params = valid_payload(context.connection.id, context.deposit_account.id)

      assert {:ok, first} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: params})

      assert {:ok, second} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: params})

      assert first.document_id == second.document_id
      assert first.document_version_id == second.document_version_id
      assert first.payload_hash == second.payload_hash

      assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 1
    end

    test "creates new version when payload changes", context do
      params = valid_payload(context.connection.id, context.deposit_account.id)

      assert {:ok, first} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: params})

      updated_params = Map.put(params, "total_amount", "1000.00")

      assert {:ok, second} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: updated_params})

      assert first.document_id == second.document_id
      refute first.document_version_id == second.document_version_id

      assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 2

      first_version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, first.document_version_id)

      second_version =
        TenantRecords.get!(context.tenant.id, CanonicalVersion, second.document_version_id)

      assert second_version.parent_version_id == first_version.id
      refute first_version.latest
      assert second_version.latest
    end

    test "keeps document identity when payload changes without connection id", context do
      params =
        valid_payload(nil, context.deposit_account.id)
        |> Map.put("source_system", "mcp")

      assert {:ok, first} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: params})

      updated_params = Map.put(params, "total_amount", "1000.00")

      assert {:ok, second} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: updated_params})

      assert first.document_id == second.document_id
      refute first.document_version_id == second.document_version_id

      assert TenantRecords.count(context.tenant.id, CanonicalVersion) == 2
    end

    test "returns validation errors for empty payload", %{tenant: tenant} do
      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(DepositReactor, %{tenant: tenant, payload: %{}})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for missing currency", %{
      tenant: tenant,
      connection: connection,
      deposit_account: deposit_account
    } do
      params = valid_payload(connection.id, deposit_account.id) |> Map.delete("currency")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(DepositReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "returns validation errors for invalid canonical status", %{
      tenant: tenant,
      connection: connection,
      deposit_account: deposit_account
    } do
      params = valid_payload(connection.id, deposit_account.id) |> Map.put("status", "completed")

      assert {:error, %Reactor.Error.Invalid{} = error} =
               Reactor.run(DepositReactor, %{tenant: tenant, payload: params})

      assert Enum.any?(error.errors, fn
               %Reactor.Error.Invalid.RunStepError{error: {:invalid_payload, _}} -> true
               _ -> false
             end)
    end

    test "enqueues RunPoliciesWorker after persisting", context do
      params = valid_payload(context.connection.id, context.deposit_account.id)

      assert {:ok, result} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: params})

      jobs = all_enqueued(worker: Backfill.Workers.RunPoliciesWorker)
      assert length(jobs) == 1

      job = hd(jobs)
      assert job.args["version_id"] == result.document_version_id
      assert job.args["tenant_id"] == context.tenant.id
    end

    test "persists document lines from line_items", context do
      params =
        valid_payload(context.connection.id, context.deposit_account.id)
        |> Map.put("line_items", [
          %{
            "line_key" => Ecto.UUID.generate(),
            "amount" => "200.00",
            "description" => "Check #1001",
            "source_document_type" => "other",
            "source_id" => "pmt_1",
            "account_id" => context.line_account.id
          },
          %{
            "line_key" => Ecto.UUID.generate(),
            "amount" => "300.00",
            "description" => "Check #1002",
            "source_document_type" => "other",
            "source_id" => "pmt_2",
            "account_id" => context.line_account.id
          }
        ])

      assert {:ok, result} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: params})

      lines =
        DocumentLine
        |> where([l], l.version_id == ^result.document_version_id)
        |> then(&TenantRecords.all(context.tenant.id, &1))

      assert length(lines) == 2
    end

    test "persists zero lines when no line_items", context do
      params = valid_payload(context.connection.id, context.deposit_account.id)

      assert {:ok, result} =
               Reactor.run(DepositReactor, %{tenant: context.tenant, payload: params})

      lines =
        DocumentLine
        |> where([l], l.version_id == ^result.document_version_id)
        |> then(&TenantRecords.all(context.tenant.id, &1))

      assert lines == []
    end
  end

  defp valid_payload(connection_id, deposit_account_id) do
    payload = %{
      "deposit_id" => "dep_#{System.unique_integer([:positive])}",
      "currency" => "USD",
      "total_amount" => "500.00",
      "deposit_date" => ~D[2025-01-15],
      "deposit_to_account_id" => deposit_account_id,
      "memo" => "Weekly deposit"
    }

    if connection_id do
      Map.put(payload, "connection_id", connection_id)
    else
      payload
    end
  end

  defp account!(tenant, prefix, type, sub_type) do
    Ledger.create_canonical_account!(
      %{
        tenant_id: tenant.id,
        source_system: "manual",
        source_id: "deposit-reactor-#{prefix}-#{System.unique_integer([:positive])}",
        name: "Deposit Reactor #{prefix}",
        type: type,
        sub_type: sub_type,
        active: true
      },
      tenant: tenant.id,
      authorize?: false
    )
  end
end
