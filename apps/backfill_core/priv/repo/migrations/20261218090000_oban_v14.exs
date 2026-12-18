# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.ObanV14 do
  use Ecto.Migration

  # oban 2.24 (oban_web 2.13, CVE-2026-152186) expects schema version 14.
  def up do
    Oban.Migrations.up(version: 14)
    Oban.Met.Migration.up()
  end

  def down, do: Oban.Migrations.down(version: 12)
end
