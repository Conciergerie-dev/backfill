# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.Config do
  @moduledoc """
  Resolves policy configuration including account code mappings from slots.

  Account codes are resolved by looking up finance_accounts that have semantic
  slots assigned. Each slot (e.g., "ar", "revenue") maps to an account code.

  ## Slot Validation

  Before policy execution, required slots must be validated:

      case Config.validate_slots(tenant_id, required_slots) do
        :ok -> # proceed with execution
        {:error, {:missing_slots, missing}} -> # handle missing slots
      end

  ## Error Messages

  The module provides human-readable error messages for slot configuration issues:

      Config.format_slot_error({:missing_slots, ["ar", "revenue"]})
      # => "Missing account assignments: No account assigned to 'ar' slot, ..."
  """

  alias Backfill.Resources.Finance.Account
  require Ash.Query

  @doc """
  Builds a combined code and ID map for policy execution.

  Returns a map of slot -> %{code: string, id: uuid}, e.g.:
  %{
    "ar" => %{code: "1100", id: "550e8400-..."},
    "revenue" => %{code: "4000", id: "550e8400-..."}
  }

  This is the preferred format for policy packs that need both values.
  """
  def account_map_for_tenant(tenant_id) do
    assignments = get_slot_assignments_with_ids(tenant_id)

    if map_size(assignments) > 0 do
      assignments
    else
      # Fallback to defaults with nil IDs
      default_account_codes()
      |> Enum.map(fn {slot, code} -> {slot, %{code: code, id: nil}} end)
      |> Map.new()
    end
  end

  @doc """
  Validates that all required slots have accounts assigned for a tenant.

  Returns `:ok` if all slots are assigned, or `{:error, {:missing_slots, [slot, ...]}}`.

  ## Examples

      iex> validate_slots(tenant_id, ["ar", "revenue", "cash"])
      :ok

      iex> validate_slots(tenant_id, ["ar", "revenue", "nonexistent"])
      {:error, {:missing_slots, ["nonexistent"]}}
  """
  def validate_slots(tenant_id, required_slots) when is_list(required_slots) do
    assigned = get_slot_assignments(tenant_id)
    missing = Enum.reject(required_slots, &Map.has_key?(assigned, &1))

    if Enum.empty?(missing) do
      :ok
    else
      {:error, {:missing_slots, missing}}
    end
  end

  @doc """
  Validates slots with fallback to defaults if no assignments exist.

  This is a softer validation that allows fallback to default account codes.
  Use `validate_slots/2` for strict validation.
  """
  def validate_slots_with_fallback(tenant_id, required_slots) when is_list(required_slots) do
    assigned = get_slot_assignments(tenant_id)

    if map_size(assigned) == 0 do
      # No slots configured - will use defaults
      :ok
    else
      validate_slots(tenant_id, required_slots)
    end
  end

  @doc """
  Formats a slot error into a human-readable message.

  ## Examples

      iex> format_slot_error({:missing_slots, ["ar", "revenue"]})
      "Missing account assignments: No account assigned to 'ar' slot, No account assigned to 'revenue' slot"
  """
  def format_slot_error({:missing_slots, slots}) when is_list(slots) do
    messages = Enum.map_join(slots, ", ", &"No account assigned to '#{&1}' slot")
    "Missing account assignments: #{messages}"
  end

  def format_slot_error({:invalid_slot, slot}) do
    valid_slots = Account.valid_slots() |> Enum.join(", ")
    "Invalid slot '#{slot}'. Valid slots are: #{valid_slots}"
  end

  def format_slot_error(error), do: inspect(error)

  @doc """
  Returns a list of slot descriptions for UI display.
  """
  def slot_descriptions do
    %{
      "ar" => %{name: "Accounts Receivable", description: "Used for Invoice, Payment, CreditMemo"},
      "ap" => %{
        name: "Accounts Payable",
        description: "Used for VendorBill, BillPayment, VendorCredit"
      },
      "revenue" => %{
        name: "Revenue/Sales",
        description: "Used for Invoice, SalesReceipt, CreditMemo"
      },
      "cash" => %{
        name: "Cash/Bank (operating)",
        description: "Used for Payment, Refund, SalesReceipt"
      },
      "bank" => %{name: "Bank (for payouts)", description: "Used for Payout, PayoutReversal"},
      "credit_card" => %{
        name: "Credit Card",
        description: "Used for credit card bank account transactions"
      },
      "owner_equity" => %{
        name: "Owner's Equity",
        description: "Used for owner contributions and distributions"
      },
      "stripe_clearing" => %{
        name: "Stripe Clearing/Holding",
        description: "Used for Payout, StripeFee, Dispute"
      },
      "stripe_fees" => %{name: "Stripe Processing Fees", description: "Used for StripeFee"},
      "tax" => %{
        name: "Tax Payable/Collected",
        description: "Used for Invoice, SalesReceipt with tax"
      },
      "tax_recoverable" => %{
        name: "VAT Recoverable",
        description: "Used for VendorBill, VendorCredit, Expense with deductible VAT"
      },
      "refund_expense" => %{
        name: "Refund/Return Expense",
        description: "Used for Refund, CreditMemo"
      },
      "dispute_expense" => %{name: "Chargeback Expense", description: "Used for Dispute"},
      "expense" => %{name: "General Expense", description: "Used for VendorBill"},
      "inventory" => %{name: "Inventory", description: "Used for VendorBill inventory lines"},
      "discount" => %{name: "Discounts Given", description: "Used for Invoice with discounts"},
      "shipping_income" => %{
        name: "Shipping Income",
        description: "Used for shipping/freight charged on Invoice, SalesReceipt, CreditMemo"
      },
      "shipping_cost" => %{
        name: "Shipping Cost",
        description: "Used for shipping/freight costs on VendorBill and VendorCredit"
      },
      "cogs" => %{name: "Cost of Goods Sold", description: "Used for E-commerce product costs"},
      "opening_balance_equity" => %{
        name: "Opening Balance Equity",
        description: "Used for balance adjustments on bank/credit card accounts"
      },
      "realized_fx_gain" => %{
        name: "Realized FX Gain",
        description: "Used for gains when foreign monetary balances settle"
      },
      "realized_fx_loss" => %{
        name: "Realized FX Loss",
        description: "Used for losses when foreign monetary balances settle"
      },
      "unrealized_fx_gain" => %{
        name: "Unrealized FX Gain",
        description: "Used for period-end gains from foreign balance remeasurement"
      },
      "unrealized_fx_loss" => %{
        name: "Unrealized FX Loss",
        description: "Used for period-end losses from foreign balance remeasurement"
      }
    }
  end

  # Slot requirements by document type
  @required_slots_by_type %{
    "invoice" => ["ar", "revenue"],
    "payment" => ["ar", "cash"],
    "sales_receipt" => ["revenue", "cash"],
    "credit_memo" => ["ar", "refund_expense"],
    "refund" => ["cash", "refund_expense"],
    "payout" => ["stripe_clearing", "bank"],
    "stripe_fee" => ["stripe_clearing", "stripe_fees"],
    "dispute" => ["stripe_clearing", "dispute_expense"],
    "vendor_bill" => ["ap", "expense"],
    "bill_payment" => ["ap", "cash"]
  }

  @default_required_slots ["ar", "revenue", "cash"]

  @doc """
  Returns the required slots for a document type.
  """
  def required_slots_for_document_type(document_type) do
    Map.get(@required_slots_by_type, document_type, @default_required_slots)
  end

  @doc """
  Checks slot coverage for a tenant and returns a summary.

  Returns a map with:
  - `:assigned` - Number of slots with accounts
  - `:total` - Total valid slots
  - `:missing` - List of unassigned slots
  - `:assigned_slots` - List of assigned slot names
  """
  def check_slot_coverage(tenant_id) do
    assigned = get_slot_assignments(tenant_id)
    all_slots = Account.valid_slots()
    assigned_slots = Map.keys(assigned)

    missing = Enum.reject(all_slots, &(&1 in assigned_slots))

    %{
      assigned: length(assigned_slots),
      total: length(all_slots),
      missing: missing,
      assigned_slots: assigned_slots
    }
  end

  @doc """
  Returns all slot assignments for a tenant as a map of slot -> code.
  """
  def get_slot_assignments(tenant_id) do
    Account
    |> Ash.Query.for_read(:with_slots, %{}, tenant: tenant_id)
    |> Ash.read!()
    |> Enum.reduce(%{}, fn account, acc ->
      if account.slot do
        # Use code if available, otherwise use a placeholder indicating the slot is assigned
        # This ensures slot coverage works even for accounts without codes
        code = account.code || "[no code]"
        Map.put(acc, account.slot, code)
      else
        acc
      end
    end)
  end

  @doc """
  Returns all slot assignments with code, ID, and source_id for a tenant.

  Returns a map of slot -> %{code: string | nil, id: uuid, source_id: string | nil}.
  Account codes are optional (especially for QBO accounts).
  When code is nil, source_id can be used as a fallback for QBO mapping.
  """
  def get_slot_assignments_with_ids(tenant_id) do
    Account
    |> Ash.Query.for_read(:with_slots, %{}, tenant: tenant_id)
    |> Ash.read!()
    |> Enum.reduce(%{}, fn account, acc ->
      if account.slot do
        Map.put(acc, account.slot, %{
          code: account.code,
          id: account.id,
          source_id: account.source_id
        })
      else
        acc
      end
    end)
  end

  @doc """
  Returns default account codes for tenants without slot configuration.

  These are fallback values used when no accounts have slots assigned.
  """
  def default_account_codes do
    %{
      "ar" => "1100",
      "ap" => "2000",
      "revenue" => "4000",
      "cash" => "1000",
      "bank" => "1010",
      "credit_card" => "2100",
      "owner_equity" => "3000",
      "stripe_clearing" => "1050",
      "stripe_fees" => "6100",
      "tax" => "2200",
      "refund_expense" => "5500",
      "dispute_expense" => "5600",
      "expense" => "5000",
      "inventory" => "1200",
      "discount" => "4100",
      "shipping_income" => "4200",
      "shipping_cost" => "5200",
      "cogs" => "5100"
    }
  end

  @doc """
  Resolves the posting mode for a policy execution.

  Resolution order:
  1. Policy-level override (from AccountingPolicy.policy_config)
  2. Per-document-type setting (from tenant.approval_settings)
  3. Tenant-level setting (posting_mode)
  4. Default to :auto_post

  Returns :auto_post or :require_approval
  """
  def get_posting_mode(policy_meta, tenant, document_type \\ nil) do
    policy_config = Map.get(policy_meta, :policy_config) || %{}

    policy_posting_mode =
      Map.get(
        %{
          :auto_post => :auto_post,
          "auto_post" => :auto_post,
          :require_approval => :require_approval,
          "require_approval" => :require_approval
        },
        Map.get(policy_config, :posting_mode) || Map.get(policy_config, "posting_mode")
      )

    cond do
      policy_posting_mode in [:auto_post, :require_approval] ->
        policy_posting_mode

      document_type != nil ->
        Backfill.ApprovalSettings.posting_mode_for(tenant, document_type)

      tenant.posting_mode in [:auto_post, :require_approval] ->
        tenant.posting_mode

      true ->
        :auto_post
    end
  end

  # Slot requirements by policy category
  @required_slots_by_category %{
    "saas" => ["ar", "revenue", "cash", "stripe_clearing", "stripe_fees", "tax"],
    "ecommerce" => [
      "ar",
      "revenue",
      "cash",
      "stripe_clearing",
      "stripe_fees",
      "tax",
      "shipping_income",
      "shipping_cost",
      "cogs",
      "inventory"
    ],
    "fintech" => ["ar", "revenue", "cash", "stripe_clearing", "stripe_fees", "bank"],
    "marketplace" => ["ar", "ap", "revenue", "cash", "stripe_clearing", "stripe_fees"],
    "custom" => ["ar", "revenue", "cash"]
  }

  @doc """
  Returns the typical slots required for a policy category.

  Each category has different slot requirements based on the types of
  documents and journal entries that are typically generated.

  ## Examples

      iex> required_slots_for_category("saas")
      ["ar", "revenue", "cash", "stripe_clearing", "stripe_fees", "tax"]
  """
  def required_slots_for_category(category) when is_binary(category) do
    Map.get(@required_slots_by_category, category, @default_required_slots)
  end

  def required_slots_for_category(_), do: @default_required_slots
end
