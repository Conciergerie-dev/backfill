# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Finance.Account do
  @moduledoc """
  Ash resource for chart of accounts.

  Each account can have a `slot` indicating its semantic purpose for journal entries.
  Policy packs reference slots (e.g., "ar", "revenue") rather than account codes,
  allowing flexible account mapping per tenant.

  ## Slots

  Valid slots and their purposes:
  - `ar` - Accounts Receivable (Invoice, Payment, CreditMemo)
  - `ap` - Accounts Payable (VendorBill, BillPayment, VendorCredit)
  - `revenue` - Revenue/Sales (Invoice, SalesReceipt)
  - `cash` - Cash/Bank for operations (Payment, Refund, SalesReceipt)
  - `bank` - Bank account for payouts (Payout, PayoutReversal)
  - `credit_card` - Credit card liability (bank feed reconciliation)
  - `owner_equity` - Owner's equity/draws (manual JEs, distributions)
  - `stripe_clearing` - Stripe Clearing/Holding (Payout, StripeFee, Dispute)
  - `stripe_fees` - Stripe Processing Fees (StripeFee)
  - `tax` - Tax Payable/Collected (Invoice, SalesReceipt)
  - `refund_expense` - Refund/Return Expense (Refund, CreditMemo)
  - `dispute_expense` - Chargeback Expense (Dispute)
  - `expense` - General Expense (VendorBill)
  - `inventory` - Inventory (VendorBill)
  - `discount` - Discounts Given (Invoice)
  - `shipping_income` - Shipping/Freight Income (Invoice, SalesReceipt, CreditMemo)
  - `shipping_cost` - Shipping/Freight Cost (VendorBill, VendorCredit)
  - `cogs` - Cost of Goods Sold (E-commerce)
  - `realized_fx_gain` / `realized_fx_loss` - Settlement exchange differences
  - `unrealized_fx_gain` / `unrealized_fx_loss` - Period-end remeasurement differences

  ## Source Systems

  - `template` - Created from platform template during onboarding
  - `manual` - Created by user in Backfill UI
  - `quickbooks` - Imported from QuickBooks Online
  - `netsuite` - Imported from NetSuite
  - `xero` - Imported from Xero
  """
  use Ash.Resource,
    domain: Backfill.Domains.Ledger,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  alias Backfill.Resources.Finance.Changes.GenerateAccountCode
  alias Backfill.Resources.Finance.Validations.SlotValidation
  alias Backfill.Resources.Finance.Validations.SlotUniquenessValidation

  @valid_slots ~w(ar ap revenue cash bank credit_card owner_equity stripe_clearing stripe_fees tax tax_recoverable
                  refund_expense dispute_expense expense inventory discount shipping_income
                  shipping_cost cogs opening_balance_equity realized_fx_gain realized_fx_loss
                  unrealized_fx_gain unrealized_fx_loss)

  @valid_source_systems ~w(template manual quickbooks netsuite xero)

  @valid_account_types ~w(asset liability equity revenue expense)

  # Sub-types provide finer granularity within each account type
  # These map to QBO's "Detail Type" concept
  # Note: Using distinct keys for asset vs liability variants (other_current_asset vs other_current_liability)
  @valid_sub_types_by_type %{
    "asset" => ~w(bank accounts_receivable other_current_asset fixed other_asset),
    "liability" => ~w(accounts_payable credit_card other_current_liability long_term),
    "equity" => ~w(owner_equity retained_earnings opening_balance),
    "revenue" => ~w(income other_income),
    "expense" => ~w(expense cogs other_expense)
  }

  @all_valid_sub_types @valid_sub_types_by_type |> Map.values() |> List.flatten() |> Enum.uniq()

  postgres do
    table("finance_accounts")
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
    attribute(:code, :string)
    # e.g., asset, liability, equity, revenue, expense
    attribute(:type, :string)
    attribute(:description, :string)
    attribute(:active, :boolean, default: true)
    attribute(:metadata, :map, default: %{})

    # Semantic slot - indicates the purpose of this account for journal entries
    # Only one active account per slot per tenant (enforced by unique index)
    attribute(:slot, :string, allow_nil?: true)
    attribute(:subsidiary_id, :string, allow_nil?: true)

    # Parent account for hierarchical COA (e.g., "Travel" is parent of "Travel:Airfare")
    # The `name` field stores the full hierarchical name (e.g., "Travel:Airfare")
    # Use `leaf_name/1` to get just the last segment for display in indented lists
    attribute(:parent_account_id, :uuid, allow_nil?: true)

    # Sub-type provides finer granularity within type (e.g., "bank" within "asset")
    # Maps to QBO's "Detail Type" concept
    attribute(:sub_type, :string, allow_nil?: true)

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    # With attribute-based multitenancy, tenant_id must be in the identity
    # because AshPostgres adds it to the ON CONFLICT clause.
    identity(:source_identity, [:tenant_id, :connection_id, :source_system, :source_id],
      nils_distinct?: false
    )

    # Code must be unique within tenant (NULL codes are allowed and don't conflict)
    # tenant_id is added automatically by AshPostgres
    identity(:code_unique, [:code], nils_distinct?: true)
  end

  # Return valid slots for use in UI dropdowns and validation
  def valid_slots, do: @valid_slots
  def valid_source_systems, do: @valid_source_systems
  def valid_account_types, do: @valid_account_types
  def valid_sub_types, do: @all_valid_sub_types
  def valid_sub_types_for_type(type), do: Map.get(@valid_sub_types_by_type, type, [])

  @doc """
  Checks if a sub_type is valid for the given account type.
  """
  def valid_sub_type?(type, sub_type) when is_binary(type) and is_binary(sub_type) do
    sub_type in valid_sub_types_for_type(type)
  end

  def valid_sub_type?(_, nil), do: true
  def valid_sub_type?(_, _), do: false

  @doc """
  Extracts the leaf name from a hierarchical account name.

  ## Examples

      iex> leaf_name("Travel:Airfare")
      "Airfare"

      iex> leaf_name("Owner's Draws:401k Contributions")
      "401k Contributions"

      iex> leaf_name("Cash")
      "Cash"
  """
  def leaf_name(nil), do: nil

  def leaf_name(name) when is_binary(name) do
    name |> String.split(":") |> List.last()
  end

  @doc """
  Extracts the parent path from a hierarchical account name.
  Returns nil if the account has no parent.

  ## Examples

      iex> parent_name("Travel:Airfare")
      "Travel"

      iex> parent_name("Personal expenses:Federal taxes")
      "Personal expenses"

      iex> parent_name("Cash")
      nil
  """
  def parent_name(nil), do: nil

  def parent_name(name) when is_binary(name) do
    case String.split(name, ":") do
      [_single] -> nil
      parts -> parts |> Enum.drop(-1) |> Enum.join(":")
    end
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    # Self-referential relationship for account hierarchy
    belongs_to :parent_account, __MODULE__ do
      attribute_type(:uuid)
      source_attribute(:parent_account_id)
      allow_nil?(true)
    end

    has_many :sub_accounts, __MODULE__ do
      destination_attribute(:parent_account_id)
    end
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
        :code,
        :type,
        :sub_type,
        :description,
        :active,
        :metadata,
        :slot,
        :subsidiary_id,
        :parent_account_id
      ])

      # Auto-generate code if not provided
      change(GenerateAccountCode)
      validate(SlotValidation)
      validate(SlotUniquenessValidation)
    end

    update :update do
      primary?(true)
      require_atomic?(false)

      accept([
        :name,
        :code,
        :type,
        :sub_type,
        :description,
        :active,
        :metadata,
        :slot,
        :subsidiary_id,
        :parent_account_id
      ])

      validate(SlotValidation)
      validate(SlotUniquenessValidation)
    end

    update :assign_slot do
      description("Assign a semantic slot to this account")
      require_atomic?(false)
      accept([:slot])
      validate(SlotValidation)
      validate(Backfill.Resources.Finance.Validations.SlotUniquenessValidation)
    end

    update :clear_slot do
      description("Remove the slot assignment from this account")
      change(set_attribute(:slot, nil))
    end

    read :by_source do
      description("List accounts filtered by source system")
      argument(:source_system, :string, allow_nil?: false)

      filter(expr(source_system == ^arg(:source_system)))
    end

    read :by_type do
      description("List accounts filtered by type")
      argument(:account_type, :string, allow_nil?: false)

      filter(expr(type == ^arg(:account_type)))
    end

    read :active_by_source do
      description("List active accounts for a source system")
      argument(:source_system, :string, allow_nil?: false)

      filter(expr(source_system == ^arg(:source_system) and active == true))
    end

    read :by_slot do
      description("Find the active account assigned to a specific slot")
      argument(:slot, :string, allow_nil?: false)

      filter(expr(slot == ^arg(:slot) and active == true))
    end

    read :with_slots do
      description("List all accounts that have slots assigned")

      filter(expr(not is_nil(slot) and active == true))
    end

    read :without_slots do
      description("List all active accounts without slot assignments")

      filter(expr(is_nil(slot) and active == true))
    end

    read :top_level do
      description("List all top-level accounts (no parent)")

      filter(expr(is_nil(parent_account_id)))
    end

    read :children_of do
      description("List all direct children of a parent account")
      argument(:parent_id, :uuid, allow_nil?: false)

      filter(expr(parent_account_id == ^arg(:parent_id)))
    end

    read :by_sub_type do
      description("List accounts filtered by sub_type")
      argument(:sub_type, :string, allow_nil?: false)

      filter(expr(sub_type == ^arg(:sub_type) and active == true))
    end
  end
end
