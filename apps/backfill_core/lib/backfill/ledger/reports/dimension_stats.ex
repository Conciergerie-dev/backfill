# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.DimensionStats do
  @moduledoc "Statistics and validation insights for tenant dimensions."

  import Ecto.Query

  alias Backfill.Domains.Ledger
  alias Backfill.Permissions
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalVersion, QuarantineRecord}

  @doc "Returns definition counts, open issue counts and the five most recent dimension issues."
  @spec get_stats(Ecto.UUID.t(), keyword()) :: map()
  def get_stats(tenant_id, opts \\ []) do
    with_report_scope(tenant_id, opts, fn actor ->
      definitions = Ledger.list_dimension_definitions!(tenant: tenant_id, actor: actor)
      active = Enum.count(definitions, & &1.active)
      issues = dimension_issues(tenant_id)

      %{
        definitions: %{
          total: length(definitions),
          active: active,
          inactive: length(definitions) - active,
          with_required_scopes: Enum.count(definitions, &(&1.required_scopes != []))
        },
        quarantine: %{open_dimension_issues: Repo.aggregate(where(issues, status: :open), :count)},
        recent_issues: Repo.all(recent_issues(issues, 5))
      }
    end)
  end

  @doc "Returns quarantine records with dimension-related validation issues."
  @spec get_dimension_quarantine_records(Ecto.UUID.t(), keyword()) :: [map()]
  def get_dimension_quarantine_records(tenant_id, opts \\ []) do
    with_report_scope(tenant_id, opts, fn _actor ->
      tenant_id
      |> dimension_issues()
      |> recent_issues(Keyword.get(opts, :limit, 10))
      |> select_merge([q], %{details: q.details})
      |> Repo.all()
    end)
  end

  @doc "Finds keys on recent canonical versions without an active dimension definition."
  @spec find_unknown_dimension_keys(Ecto.UUID.t(), keyword()) :: [String.t()]
  def find_unknown_dimension_keys(tenant_id, opts \\ []) do
    with_report_scope(tenant_id, opts, fn actor ->
      definitions = Ledger.list_active_dimension_definitions!(tenant: tenant_id, actor: actor)

      from(cv in CanonicalVersion,
        where: cv.tenant_id == ^tenant_id,
        where: fragment("jsonb_typeof(?->'dimensions') = 'object'", cv.payload),
        order_by: [desc: cv.inserted_at],
        limit: 100,
        select: fragment("jsonb_object_keys(?->'dimensions')", cv.payload)
      )
      |> Repo.all()
      |> MapSet.new()
      |> MapSet.difference(MapSet.new(definitions, & &1.key))
      |> MapSet.to_list()
    end)
  end

  defp with_report_scope(tenant_id, opts, fun) do
    actor = Keyword.get(opts, :actor)
    Permissions.authorize_tenant!(actor, tenant_id, "finance:read")
    Repo.with_tenant(tenant_id, fn -> fun.(actor) end)
  end

  defp dimension_issues(tenant_id) do
    from(q in QuarantineRecord,
      where: q.tenant_id == ^tenant_id,
      where:
        ilike(q.reason, "%dimension%") or
          fragment("?->>'dimension_errors' IS NOT NULL", q.details)
    )
  end

  defp recent_issues(issues, limit) do
    from(q in issues,
      order_by: [desc: q.inserted_at, desc: q.id],
      limit: ^limit,
      select: %{
        id: q.id,
        reason: q.reason,
        workflow: q.workflow,
        status: type(q.status, :string),
        inserted_at: q.inserted_at
      }
    )
  end
end
