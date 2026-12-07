# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.IdempotencyCleanupWorkerTest do
  use Backfill.DataCase, async: true

  alias Backfill.ApiClients
  alias Backfill.ApiClients.IdempotencyRecord
  alias Backfill.Workers.IdempotencyCleanupWorker
  import Backfill.ApiClientsFixtures
  import Backfill.TenantsFixtures

  test "perform/1 removes expired idempotency records and keeps fresh records" do
    now = DateTime.utc_now()
    tenant = tenant_fixture()
    client = api_client_fixture(%{tenant: tenant})

    expired =
      create_record!(
        tenant,
        client,
        "expired-#{System.unique_integer([:positive])}",
        DateTime.add(now, -60, :second)
      )

    fresh =
      create_record!(
        tenant,
        client,
        "fresh-#{System.unique_integer([:positive])}",
        DateTime.add(now, 60, :second)
      )

    assert :ok = IdempotencyCleanupWorker.perform(%Oban.Job{args: %{}})

    assert nil == get_record(tenant.id, expired.id)
    assert %IdempotencyRecord{id: fresh_id} = get_record(tenant.id, fresh.id)
    assert fresh_id == fresh.id
  end

  defp create_record!(tenant, client, key, expires_at) do
    assert {:ok, {:started, record}} =
             ApiClients.claim_idempotency_key(tenant.id, client.id, key, %{
               method: "POST",
               path: "/v1/accounts",
               query_string: "",
               request_hash: :crypto.hash(:sha256, key)
             })

    Repo.with_tenant(tenant.id, fn ->
      record
      |> IdempotencyRecord.changeset(%{expires_at: expires_at})
      |> Repo.update!()
    end)
  end

  defp get_record(tenant_id, record_id) do
    Repo.with_tenant(tenant_id, fn ->
      Repo.get(IdempotencyRecord, record_id)
    end)
  end
end
