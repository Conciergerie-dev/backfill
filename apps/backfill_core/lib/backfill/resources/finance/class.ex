# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Class do
  @moduledoc """
  Ash resource for class/category canonical documents.

  Classes in QBO are used for tracking transactions by business segment,
  department, location, or any other meaningful grouping.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("finance_classes")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:connection_id, :uuid, allow_nil?: true)
    attribute(:source_system, :string, allow_nil?: false)
    attribute(:source_id, :string, allow_nil?: false)
    attribute(:name, :string, allow_nil?: false)
    attribute(:fully_qualified_name, :string)
    attribute(:parent_id, :string)
    attribute(:sub_class, :boolean, default: false)
    attribute(:active, :boolean, default: true)
    attribute(:metadata, :map, default: %{})
    timestamps(type: :utc_datetime_usec)
  end

  identities do
    # With attribute-based multitenancy, tenant_id must be in the identity
    # because AshPostgres adds it to the ON CONFLICT clause
    identity(:source_identity, [:tenant_id, :connection_id, :source_system, :source_id])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :destroy])

    create :ingest do
      primary?(true)
      upsert?(true)
      upsert_identity(:source_identity)

      accept([
        :tenant_id,
        :connection_id,
        :source_system,
        :source_id,
        :name,
        :fully_qualified_name,
        :parent_id,
        :sub_class,
        :active,
        :metadata
      ])
    end

    create :create do
      description("Create a class manually (not from a source system)")

      accept([:name, :fully_qualified_name, :parent_id, :active, :metadata])

      change(fn changeset, _context ->
        changeset
        |> Ash.Changeset.force_change_attribute(:tenant_id, changeset.tenant)
        |> Ash.Changeset.force_change_attribute(:source_system, "manual")
        |> Ash.Changeset.force_change_attribute(
          :source_id,
          "manual_#{:erlang.unique_integer([:positive])}"
        )
      end)
    end

    update :update do
      primary?(true)
      require_atomic?(false)

      accept([:name, :fully_qualified_name, :parent_id, :sub_class, :active, :metadata])
    end

    update :activate do
      description("Activate this class")
      change(set_attribute(:active, true))
    end

    update :deactivate do
      description("Deactivate this class")
      change(set_attribute(:active, false))
    end

    read :by_source do
      description("List classes filtered by source system")
      argument(:source_system, :string, allow_nil?: false)

      filter(expr(source_system == ^arg(:source_system)))
    end

    read :active_by_source do
      description("List active classes for a source system")
      argument(:source_system, :string, allow_nil?: false)

      filter(expr(source_system == ^arg(:source_system) and active == true))
    end

    read :active do
      description("List active classes")
      filter(expr(active == true))
    end
  end
end
