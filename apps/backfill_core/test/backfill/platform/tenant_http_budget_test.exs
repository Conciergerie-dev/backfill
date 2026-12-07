# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Platform.TenantHttpBudgetTest do
  use ExUnit.Case, async: false

  alias Backfill.Platform.TenantHttpBudget

  setup do
    TenantHttpBudget.reset()
    on_exit(fn -> TenantHttpBudget.reset() end)
    :ok
  end

  test "prunes stale tenant windows during budget checks" do
    now = System.monotonic_time(:millisecond)

    :sys.replace_state(TenantHttpBudget, fn _state ->
      %{
        "stale-tenant" => {now - 1_500, 1},
        "current-tenant" => {now, 1}
      }
    end)

    TenantHttpBudget.check!("new-tenant")

    state = :sys.get_state(TenantHttpBudget)

    refute Map.has_key?(state, "stale-tenant")
    assert Map.has_key?(state, "current-tenant")
    assert Map.has_key?(state, "new-tenant")
  end
end
