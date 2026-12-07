# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.DimensionValue do
  @moduledoc """
  Ash resource for dimension values.

  When a dimension definition has type `:enum` and `config.use_value_set` is true,
  this resource holds the allowed values. Values can form hierarchies via `parent_id`
  for tree-based rollups (e.g., department hierarchies, location trees).

  ## Hierarchies

  Values can reference a parent value within the same dimension to form a tree:

      Headquarters (id: 1, parent_id: nil)
      ├── US West (id: 2, parent_id: 1)
      │   ├── San Francisco (id: 3, parent_id: 2)
      │   └── Los Angeles (id: 4, parent_id: 2)
      └── US East (id: 5, parent_id: 1)
          ├── New York (id: 6, parent_id: 5)
          └── Boston (id: 7, parent_id: 5)

  Reports can then roll up by hierarchy level or filter by subtree.

  ## Example

      %DimensionValue{
        dimension_definition_id: "abc-123",
        value: "us_west",
        label: "US West Region",
        parent_id: "xyz-789",  # References parent DimensionValue
        sort_order: 1,
        metadata: %{"timezone" => "America/Los_Angeles"}
      }
  """
  use Ash.Resource,
    domain: Backfill.Domains.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("finance_dimension_values")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:dimension_definition_id, :uuid, allow_nil?: false)

    # The actual value stored in the dimensions map
    # Must be unique within the dimension definition
    attribute(:value, :string, allow_nil?: false)

    # Human-readable label for UI display
    attribute(:label, :string, allow_nil?: false)

    # Optional description
    attribute(:description, :string)

    # Parent value ID for hierarchies (self-reference)
    attribute(:parent_id, :uuid)

    # Full path from root (computed/cached for efficient queries)
    # e.g., ["headquarters", "us_west", "san_francisco"]
    attribute(:path, {:array, :string}, default: [])

    # Depth in the hierarchy (0 = root)
    attribute(:depth, :integer, default: 0)

    # Sort order within the parent (or at root level)
    attribute(:sort_order, :integer, default: 0)

    # Whether this value is active
    attribute(:active, :boolean, default: true)

    # Optional metadata for integration mappings or additional context
    attribute(:metadata, :map, default: %{})

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    # Each value must be unique within a dimension definition
    identity(:dimension_value, [:tenant_id, :dimension_definition_id, :value])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to(:dimension_definition, Backfill.Resources.Finance.DimensionDefinition,
      attribute_type: :uuid,
      source_attribute: :dimension_definition_id
    )

    # Self-reference for hierarchy
    belongs_to(:parent, __MODULE__,
      attribute_type: :uuid,
      source_attribute: :parent_id
    )

    has_many(:children, __MODULE__, destination_attribute: :parent_id)
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :dimension_definition_id,
        :value,
        :label,
        :description,
        :parent_id,
        :sort_order,
        :active,
        :metadata
      ])

      validate(&validate_value_format/2)
      change(&compute_hierarchy_fields/2)
    end

    update :update do
      primary?(true)
      require_atomic?(false)

      accept([
        :label,
        :description,
        :parent_id,
        :sort_order,
        :active,
        :metadata
      ])

      change(&compute_hierarchy_fields/2)
    end

    update :activate do
      description("Activate this dimension value")
      change(set_attribute(:active, true))
    end

    update :deactivate do
      description("Deactivate this dimension value")
      change(set_attribute(:active, false))
    end

    read :for_definition do
      description("List values for a dimension definition")
      argument(:dimension_definition_id, :uuid, allow_nil?: false)
      filter(expr(dimension_definition_id == ^arg(:dimension_definition_id)))
    end

    read :active_for_definition do
      description("List active values for a dimension definition")
      argument(:dimension_definition_id, :uuid, allow_nil?: false)
      filter(expr(dimension_definition_id == ^arg(:dimension_definition_id) and active == true))
    end

    read :children_of do
      description("List children of a parent value")
      argument(:parent_id, :uuid, allow_nil?: false)
      filter(expr(parent_id == ^arg(:parent_id) and active == true))
    end

    read :roots_for_definition do
      description("List root values (no parent) for a dimension definition")
      argument(:dimension_definition_id, :uuid, allow_nil?: false)

      filter(
        expr(dimension_definition_id == ^arg(:dimension_definition_id) and is_nil(parent_id))
      )
    end

    read :by_value do
      description("Find a specific value within a dimension definition")
      argument(:dimension_definition_id, :uuid, allow_nil?: false)
      argument(:value, :string, allow_nil?: false)

      filter(
        expr(dimension_definition_id == ^arg(:dimension_definition_id) and value == ^arg(:value))
      )
    end
  end

  # Validate that the value follows naming conventions
  defp validate_value_format(changeset, _context) do
    value = Ash.Changeset.get_attribute(changeset, :value)

    cond do
      is_nil(value) ->
        :ok

      String.length(value) > 255 ->
        {:error, field: :value, message: "must be 255 characters or fewer"}

      true ->
        :ok
    end
  end

  # Compute path and depth based on parent
  defp compute_hierarchy_fields(changeset, _context) do
    parent_id = Ash.Changeset.get_attribute(changeset, :parent_id)
    value = Ash.Changeset.get_attribute(changeset, :value)
    tenant_id = Ash.Changeset.get_attribute(changeset, :tenant_id)

    if is_nil(parent_id) do
      # Root node
      changeset
      |> Ash.Changeset.force_change_attribute(:path, [value])
      |> Ash.Changeset.force_change_attribute(:depth, 0)
    else
      # For child nodes, look up the parent to derive path/depth
      case load_parent(parent_id, tenant_id) do
        {:ok, %{path: parent_path, depth: parent_depth}} when is_list(parent_path) ->
          changeset
          |> Ash.Changeset.force_change_attribute(:path, parent_path ++ [value])
          |> Ash.Changeset.force_change_attribute(:depth, (parent_depth || 0) + 1)

        {:ok, nil} ->
          # Parent not found - reject the changeset
          Ash.Changeset.add_error(changeset,
            field: :parent_id,
            message: "parent dimension value not found"
          )

        {:error, _reason} ->
          # Error loading parent - reject the changeset
          Ash.Changeset.add_error(changeset,
            field: :parent_id,
            message: "failed to load parent dimension value"
          )
      end
    end
  end

  defp load_parent(parent_id, tenant_id) do
    require Ash.Query

    __MODULE__
    |> Ash.Query.filter(id == ^parent_id)
    |> Ash.read_one(tenant: tenant_id)
  end
end
