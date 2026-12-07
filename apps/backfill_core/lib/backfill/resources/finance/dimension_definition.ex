# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.DimensionDefinition do
  @moduledoc """
  Ash resource for dimension definitions.

  Dimensions are tenant-defined metadata keys that can be attached to canonical objects,
  versions, lines, and journal entry lines. They enable FP&A slicing and filtering
  across the ledger without modifying the core schema.

  ## Dimension Types

  - `string` - Free-form text values (default)
  - `enum` - Constrained to allowed values defined in config or DimensionValue records
  - `number` - Numeric values for aggregation (future)
  - `boolean` - True/false flags (future)
  - `reference` - References to other canonical objects (future)

  ## Required Scopes

  Dimensions can be marked as required for specific document types or posting contexts:

  - `invoice` - Required when posting invoices
  - `payment` - Required when posting payments
  - `vendor_bill` - Required when posting vendor bills
  - `journal_entry` - Required on all manual journal entries
  - `all` - Required everywhere (use sparingly)

  ## Example

      %DimensionDefinition{
        key: "cost_center",
        label: "Cost Center",
        type: :enum,
        required_scopes: ["vendor_bill", "journal_entry"],
        config: %{
          "use_value_set" => true,
          "allow_custom" => false
        }
      }
  """
  use Ash.Resource,
    domain: Backfill.Domains.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  @valid_types ~w(string enum number boolean reference)
  @valid_scopes ~w(invoice payment vendor_bill bill_payment sales_receipt
                   credit_memo refund_receipt payout journal_entry all)

  postgres do
    table("finance_dimension_definitions")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)

    # The dimension key (e.g., "class", "location", "project", "cost_center")
    # Used as the key in the dimensions JSONB map
    attribute(:key, :string, allow_nil?: false)

    # Human-readable label for UI display
    attribute(:label, :string, allow_nil?: false)

    # Optional description for documentation
    attribute(:description, :string)

    # Value type for validation and UI rendering
    attribute(:type, :atom,
      allow_nil?: false,
      default: :string,
      constraints: [one_of: [:string, :enum, :number, :boolean, :reference]]
    )

    # Document types where this dimension is required for posting
    # Empty list means optional everywhere
    attribute(:required_scopes, {:array, :string}, default: [])

    # Additional configuration (e.g., for enum: use_value_set, allow_custom)
    attribute(:config, :map, default: %{})

    # Whether this dimension is active and should be used
    attribute(:active, :boolean, default: true)

    # Sort order for UI display
    attribute(:sort_order, :integer, default: 0)

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    # Each tenant can only have one dimension with a given key
    identity(:tenant_key, [:tenant_id, :key])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    # Optional: Link to allowed values if type is :enum
    has_many(:values, Backfill.Resources.Finance.DimensionValue,
      destination_attribute: :dimension_definition_id
    )
  end

  # Return valid types for validation and UI
  def valid_types, do: @valid_types
  def valid_scopes, do: @valid_scopes

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :key,
        :label,
        :description,
        :type,
        :required_scopes,
        :config,
        :active,
        :sort_order
      ])

      validate(&validate_key/2)
      validate(&validate_scopes/2)
    end

    update :update do
      primary?(true)
      require_atomic?(false)

      accept([
        :label,
        :description,
        :type,
        :required_scopes,
        :config,
        :active,
        :sort_order
      ])

      validate(&validate_scopes/2)
    end

    update :activate do
      description("Activate this dimension definition")
      change(set_attribute(:active, true))
    end

    update :deactivate do
      description("Deactivate this dimension definition")
      change(set_attribute(:active, false))
    end

    read :active do
      description("List active dimension definitions")
      filter(expr(active == true))
    end

    read :by_key do
      description("Find a dimension definition by key")
      argument(:key, :string, allow_nil?: false)
      filter(expr(key == ^arg(:key)))
    end

    read :by_scope do
      description("Find dimension definitions required for a specific scope")
      argument(:scope, :string, allow_nil?: false)

      filter(
        expr(active == true and (^arg(:scope) in required_scopes or "all" in required_scopes))
      )
    end

    read :required_for_scope do
      description("Find dimension definitions that are required for a given scope")
      argument(:scope, :string, allow_nil?: false)

      filter(
        expr(
          active == true and
            (^arg(:scope) in required_scopes or "all" in required_scopes)
        )
      )
    end
  end

  # Validate that the key follows naming conventions
  defp validate_key(changeset, _context) do
    key = Ash.Changeset.get_attribute(changeset, :key)

    cond do
      is_nil(key) ->
        :ok

      not Regex.match?(~r/^[a-z][a-z0-9_]*$/, key) ->
        {:error,
         field: :key,
         message:
           "must start with a lowercase letter and contain only lowercase letters, numbers, and underscores"}

      String.length(key) > 64 ->
        {:error, field: :key, message: "must be 64 characters or fewer"}

      true ->
        :ok
    end
  end

  # Validate that required_scopes contains only valid scope values
  defp validate_scopes(changeset, _context) do
    scopes = Ash.Changeset.get_attribute(changeset, :required_scopes) || []

    invalid_scopes = Enum.reject(scopes, &(&1 in @valid_scopes))

    if invalid_scopes == [] do
      :ok
    else
      {:error,
       field: :required_scopes,
       message: "contains invalid scopes: #{Enum.join(invalid_scopes, ", ")}"}
    end
  end
end
