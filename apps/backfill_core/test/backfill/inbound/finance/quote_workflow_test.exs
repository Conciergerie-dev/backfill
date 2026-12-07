# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.QuoteWorkflowTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures
  import Ecto.Query

  alias Ash
  alias Backfill.Domains.Document
  alias Backfill.Inbound.Finance.QuoteWorkflow
  alias Backfill.Quarantine
  alias Backfill.Repo
  alias Backfill.Resources.{DocumentLine, QuarantineRecord}

  require Ash.Query

  setup do
    tenant = tenant_fixture()

    {_user, _tenant, _membership, actor} =
      Backfill.AccountsFixtures.member_fixture(%{tenant: tenant})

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

    %{tenant: tenant, connection: connection, actor: actor}
  end

  test "persists quote document and version", %{
    tenant: tenant,
    connection: connection,
    actor: actor
  } do
    params = base_payload(connection.id)

    assert {:ok, result} = QuoteWorkflow.process(tenant, params, actor: actor)

    assert result.document_id
    assert result.document_version_id
    assert result.payload_hash

    version =
      Document.get_canonical_document_version!(result.document_version_id, tenant: tenant.id)

    assert version.latest

    lines =
      Repo.with_tenant(tenant.id, fn ->
        DocumentLine
        |> where([l], l.version_id == ^version.id)
        |> Repo.all()
      end)

    assert length(lines) == 2
  end

  test "is idempotent when the payload hash matches", %{
    tenant: tenant,
    connection: connection,
    actor: actor
  } do
    params = base_payload(connection.id)

    assert {:ok, first} = QuoteWorkflow.process(tenant, params, actor: actor)
    assert {:ok, second} = QuoteWorkflow.process(tenant, params, actor: actor)

    assert first.document_id == second.document_id
    assert first.document_version_id == second.document_version_id

    assert length(Document.list_document_versions!(first.document_id, tenant: tenant.id)) == 1
  end

  test "creates new version when payload changes", %{
    tenant: tenant,
    connection: connection,
    actor: actor
  } do
    params = base_payload(connection.id)
    assert {:ok, first} = QuoteWorkflow.process(tenant, params, actor: actor)

    updated = Map.put(params, "total_amount", "200.00")
    assert {:ok, second} = QuoteWorkflow.process(tenant, updated, actor: actor)

    refute first.document_version_id == second.document_version_id
    assert length(Document.list_document_versions!(first.document_id, tenant: tenant.id)) == 2
  end

  test "quarantines invalid payloads", %{tenant: tenant, actor: actor} do
    assert {:error, {:invalid_payload, _errors, %{quarantine_id: quarantine_id}}} =
             QuoteWorkflow.process(tenant, %{}, actor: actor)

    assert %QuarantineRecord{} = Quarantine.get!(quarantine_id, tenant: tenant.id)
  end

  defp base_payload(connection_id) do
    %{
      "quote_id" => "q_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "currency" => "USD",
      "total_amount" => "100.00",
      "status" => "draft",
      "document_number" => "Q-001",
      "issued_at" => ~U[2025-01-01 12:00:00Z],
      "lines" => [
        %{
          "amount" => "80.00",
          "description" => "Subscription",
          "quantity" => "1",
          "unit_amount" => "80.00"
        },
        %{
          "amount" => "20.00",
          "description" => "Setup",
          "quantity" => "1",
          "unit_amount" => "20.00"
        }
      ]
    }
  end
end
