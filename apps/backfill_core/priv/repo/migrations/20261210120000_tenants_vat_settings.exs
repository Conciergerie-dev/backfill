# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Repo.Migrations.TenantsVatSettings do
  use Ecto.Migration

  @moduledoc "Fork: whether the company deducts VAT, and its coefficient when it deducts part of it."

  def change do
    alter table(:tenants) do
      add :vat_settings, :map, null: false, default: %{}
    end
  end
end
