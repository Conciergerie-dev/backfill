# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.SavedView do
  @moduledoc """
  Stores persisted saved views (filters/sorts/columns) per tenant.

  SavedViews allow users to save and reuse filter configurations across
  different UI surfaces (Documents, Ledger Explorer, Canonical record pages).
  Views are shareable within a tenant and can be marked as defaults.
  """

  use Ash.Resource,
    domain: Backfill.Domains.Platform,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  require Ash.Query

  @scopes [
    :documents,
    :ledger_entries,
    :ledger_trial_balance,
    :ledger_income_statement,
    :ledger_balance_sheet,
    :invoices,
    :quotes,
    :customers,
    :vendors,
    :accounts,
    :items,
    :purchase_orders,
    :refund_receipts,
    :vendor_credits,
    :sales_orders,
    :bill_payments,
    :deposits,
    :sales_receipts,
    :expenses,
    :vendor_bills,
    :credit_memos,
    :payments,
    :transfers,
    :account_register
  ]

  postgres do
    table("saved_views")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  identities do
    identity(:unique_name_per_scope, [:tenant_id, :scope, :name])
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)

    attribute(:scope, :atom,
      allow_nil?: false,
      constraints: [one_of: @scopes],
      description: "The UI surface this view applies to"
    )

    attribute(:name, :string,
      allow_nil?: false,
      constraints: [min_length: 1, max_length: 100],
      description: "Display name for the saved view"
    )

    attribute(:description, :string,
      constraints: [max_length: 500],
      description: "Optional description of what this view filters for"
    )

    attribute(:filters, :map,
      allow_nil?: false,
      default: %{},
      description: "Filter configuration as key-value pairs (scope-specific)"
    )

    attribute(:sort, :map,
      default: %{},
      description: "Sort configuration with :by and :order keys"
    )

    attribute(:columns, {:array, :string},
      default: [],
      description: "Optional column visibility/ordering (for future use)"
    )

    attribute(:temporal_params, :map,
      default: %{},
      description: "Bitemporal query params (system_time, effective_date filters)"
    )

    attribute(:schema_version, :string,
      allow_nil?: false,
      default: "v1",
      description: "Filter schema version for migration compatibility"
    )

    attribute(:is_default, :boolean,
      default: false,
      description: "Whether this is the default view for its scope"
    )

    attribute(:shared, :boolean,
      default: true,
      description: "Whether this view is visible to all tenant users"
    )

    attribute(:created_by_id, :uuid, description: "ID of the admin user who created this view")

    timestamps(type: :utc_datetime_usec)
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)

      accept([
        :tenant_id,
        :scope,
        :name,
        :description,
        :filters,
        :sort,
        :columns,
        :temporal_params,
        :is_default,
        :shared,
        :created_by_id
      ])

      change(&clear_other_defaults/2)
    end

    update :update do
      accept([
        :name,
        :description,
        :filters,
        :sort,
        :columns,
        :temporal_params,
        :is_default,
        :shared
      ])

      require_atomic?(false)
      change(&clear_other_defaults/2)
    end

    read :for_scope do
      argument(:scope, :atom, allow_nil?: false)

      prepare(fn query, _context ->
        scope = query.arguments.scope
        Ash.Query.filter(query, scope == ^scope)
      end)
    end

    read :defaults_for_scope do
      argument(:scope, :atom, allow_nil?: false)

      prepare(fn query, _context ->
        scope = query.arguments.scope
        Ash.Query.filter(query, scope == ^scope and is_default == true)
      end)
    end
  end

  # When setting is_default to true, clear is_default on other views in the same scope
  defp clear_other_defaults(changeset, _context) do
    is_default = Ash.Changeset.get_attribute(changeset, :is_default)

    if is_default do
      Ash.Changeset.after_action(changeset, fn _changeset, record ->
        tenant_id = record.tenant_id
        scope = record.scope

        # Clear is_default on other views in the same scope
        Backfill.Resources.SavedView
        |> Ash.Query.filter(
          tenant_id == ^tenant_id and scope == ^scope and is_default == true and id != ^record.id
        )
        |> Ash.bulk_update!(:update, %{is_default: false},
          tenant: tenant_id,
          return_errors?: true,
          strategy: [:stream]
        )

        {:ok, record}
      end)
    else
      changeset
    end
  end

  @doc """
  Returns the list of valid scopes for saved views.
  """
  def scopes, do: @scopes
end
