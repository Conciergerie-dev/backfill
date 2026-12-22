# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.TenantsAutomationSettings do
  use Ecto.Migration

  @moduledoc "Fork: what the company lets Backfill validate alone, and since when."

  def change do
    alter table(:tenants) do
      add :automation_settings, :map, null: false, default: %{}
    end
  end
end
