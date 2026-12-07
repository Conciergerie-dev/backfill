# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.FeatureFlags do
  @moduledoc """
  Context for managing feature flags.

  Flag keys are defined in code (`@known_flags`). Per-tenant enablement
  is stored in the `tenant_features` table via `TenantFeature`.
  """
  require Ash.Query

  alias Backfill.Resources.TenantFeature
  alias Backfill.Tenants

  @known_flags %{}

  @doc "Returns the map of code-defined flag keys and descriptions."
  def known_flags, do: @known_flags

  @doc """
  Checks if a feature flag is enabled for a given tenant.

  Returns `true` only if a `TenantFeature` row exists with `enabled: true`.
  Flags are off by default.
  """
  def enabled?(key, tenant_id) when is_binary(key) and is_binary(tenant_id) do
    TenantFeature
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(flag_key == ^key and tenant_id == ^tenant_id and enabled == true)
    |> Ash.read!(tenant: tenant_id, authorize?: false)
    |> Enum.any?()
  end

  def enabled?(_key, _tenant_id), do: false

  @doc """
  Sets (upserts) a per-tenant enablement for a flag key.
  """
  def set_override(key, tenant_id, enabled \\ true) do
    existing =
      TenantFeature
      |> Ash.Query.for_read(:read)
      |> Ash.Query.filter(flag_key == ^key and tenant_id == ^tenant_id)
      |> Ash.read!(tenant: tenant_id, authorize?: false)
      |> List.first()

    if existing do
      existing
      |> Ash.Changeset.for_update(:update, %{enabled: enabled})
      |> Ash.update(tenant: tenant_id, authorize?: false)
    else
      TenantFeature
      |> Ash.Changeset.for_create(:create, %{
        flag_key: key,
        tenant_id: tenant_id,
        enabled: enabled
      })
      |> Ash.create(tenant: tenant_id, authorize?: false)
    end
  end

  @doc """
  Fetches a tenant feature override by id within its tenant.
  """
  def get_override(id, tenant_id) when is_binary(id) and is_binary(tenant_id) do
    TenantFeature
    |> Ash.Query.for_read(:read)
    |> Ash.Query.filter(id == ^id and tenant_id == ^tenant_id)
    |> Ash.read_one(tenant: tenant_id, authorize?: false)
  end

  @doc """
  Removes a per-tenant override (deletes the TenantFeature row).
  """
  def remove_override(tenant_feature) do
    Ash.destroy(tenant_feature, tenant: tenant_feature.tenant_id, authorize?: false)
  end

  @doc """
  Lists all overrides for a given flag key.
  """
  def list_overrides(key, tenants \\ Tenants.list_tenants()) do
    Enum.flat_map(tenants, fn tenant ->
      TenantFeature
      |> Ash.Query.for_read(:read)
      |> Ash.Query.filter(flag_key == ^key and tenant_id == ^tenant.id)
      |> Ash.read!(tenant: tenant.id, authorize?: false)
    end)
  end
end
