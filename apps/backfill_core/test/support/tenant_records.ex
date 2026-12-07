# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Test.TenantRecords do
  @moduledoc "Inspects persisted records under the same tenant isolation as the application."

  import Ecto.Query
  alias Backfill.Repo

  def all(tenant_id, query), do: read(tenant_id, query, &Repo.all/1)
  def one!(tenant_id, query), do: read(tenant_id, query, &Repo.one!/1)
  def get!(tenant_id, resource, id), do: one!(tenant_id, where(resource, id: ^id))
  def count(tenant_id, query), do: read(tenant_id, query, &Repo.aggregate(&1, :count, :id))

  def insert!(tenant_id, record), do: Repo.with_tenant(tenant_id, fn -> Repo.insert!(record) end)

  def insert_all(tenant_id, table, rows),
    do: Repo.with_tenant(tenant_id, fn -> Repo.insert_all(table, rows) end)

  defp read(tenant_id, query, read) do
    Repo.with_tenant(tenant_id, fn -> read.(where(query, tenant_id: ^tenant_id)) end)
  end
end
