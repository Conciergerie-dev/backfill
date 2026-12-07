# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.BaselineOban do
  use Ecto.Migration

  def up do
    Oban.Migrations.up(version: 11)
    Oban.Met.Migration.up()
  end
end
