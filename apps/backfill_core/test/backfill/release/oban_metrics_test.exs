# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Release.ObanMetricsTest do
  use Backfill.DataCase, async: false

  alias Ecto.Adapters.SQL

  test "the application role can collect job estimates without schema creation privileges" do
    SQL.query!(Repo, "SET LOCAL ROLE backfill_app", [])

    assert [[false]] =
             SQL.query!(Repo, "SELECT has_schema_privilege(current_user, 'public', 'CREATE')", []).rows

    assert [[estimate]] =
             SQL.query!(Repo, "SELECT public.oban_count_estimate('available', 'default')", []).rows

    assert is_integer(estimate)
  end
end
