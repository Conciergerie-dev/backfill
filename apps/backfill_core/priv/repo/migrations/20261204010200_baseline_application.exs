# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.BaselineApplication do
  use Ecto.Migration

  def up do
    # Each SQL file is one PostgreSQL statement. Keep table creation, policies
    # and grants inside this migration's transaction.
    for part <- ~w(tables functions constraints indexes foreign_keys triggers policies) do
      execute(File.read!(Path.join([__DIR__, "baseline", part <> ".sql"])))
    end

    execute(
      "GRANT EXECUTE ON FUNCTION public.backfill_navigation_badges(uuid, uuid) TO backfill_app"
    )

    execute(
      "GRANT EXECUTE ON FUNCTION public.backfill_scoped_row(anyelement, uuid, uuid, boolean) TO backfill_app"
    )
  end
end
