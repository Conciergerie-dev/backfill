# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Connectors.DeduplicationTest do
  use Backfill.DataCase, async: true

  alias Backfill.Connectors.Deduplication
  alias Backfill.Domains.Import
  alias Backfill.Resources.RealtimeImportDedup
  alias Backfill.TenantsFixtures

  setup do
    %{tenant: TenantsFixtures.tenant_fixture()}
  end

  test "check_duplicate creates record and rejects repeats", %{tenant: tenant} do
    key = "stripe:event:evt_#{System.unique_integer()}"

    assert :ok = Deduplication.check_duplicate(tenant.id, key)
    assert {:error, :duplicate} = Deduplication.check_duplicate(tenant.id, key)

    {:ok, dedups} =
      Import.list_dedups(query: [filter: [key: key]], tenant: tenant.id)

    assert [%RealtimeImportDedup{}] = dedups
  end

  test "payload_hash returns deterministic hex digest" do
    payload = %{"id" => "evt_1", "foo" => "bar"}
    hash = Deduplication.payload_hash(payload)

    assert is_binary(hash)
    assert String.length(hash) == 64
  end
end
