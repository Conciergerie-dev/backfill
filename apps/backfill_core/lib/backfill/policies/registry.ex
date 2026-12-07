# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.Registry do
  @moduledoc """
  Policy execution registry for document transformation policies.

  Policies transform canonical documents into journal entries.
  Each policy is identified by a UUID and implements the Policy behavior.

  ## Priority Ordering

  Policies are executed in priority order (lower number = higher priority).
  Default priority is 100, allowing insertion of policies before (1-99) or
  after (101+) without reordering existing policies.

  ## Exclusive Policies

  Policies marked as `exclusive: true` prevent other policies from running
  on the same document. When an exclusive policy is encountered:
  - All lower-priority (higher number) policies are skipped
  - A conflict telemetry event is emitted for visibility
  """

  import Ecto.Query
  alias Backfill.Policies.AccountingPolicy
  alias Backfill.Repo

  @callback execute(canonical_version :: map(), config :: map()) ::
              {:ok, map()} | {:error, term()}

  # Default policy UUIDs for built-in policy packs
  # AR packs
  @invoice_to_journal_policy_id "a1b2c3d4-e5f6-4a5b-8c9d-0e1f2a3b4c5d"
  @payment_to_journal_policy_id "b2c3d4e5-f6a7-5b6c-9d0e-1f2a3b4c5d6e"
  @credit_memo_to_journal_policy_id "c3d4e5f6-a7b8-6c7d-0e1f-2a3b4c5d6e7f"
  @refund_receipt_to_journal_policy_id "d4e5f6a7-b8c9-7d8e-1f2a-3b4c5d6e7f8a"
  @sales_receipt_to_journal_policy_id "e5f6a7b8-c9d0-8e9f-2a3b-4c5d6e7f8a9b"
  # AP packs
  @vendor_bill_to_journal_policy_id "f6a7b8c9-d0e1-9f0a-3b4c-5d6e7f8a9b0c"
  @bill_payment_to_journal_policy_id "a7b8c9d0-e1f2-0a1b-4c5d-6e7f8a9b0c1d"
  @vendor_credit_to_journal_policy_id "b8c9d0e1-f2a3-1b2c-5d6e-7f8a9b0c1d2e"
  # Stripe-specific packs
  @payout_to_journal_policy_id "c9d0e1f2-a3b4-2c3d-6e7f-8a9b0c1d2e3f"
  @stripe_fee_to_journal_policy_id "d0e1f2a3-b4c5-3d4e-7f8a-9b0c1d2e3f4a"
  @dispute_to_journal_policy_id "e1f2a3b4-c5d6-4e5f-8a9b-0c1d2e3f4a5b"
  @transfer_to_journal_policy_id "f2a3b4c5-d6e7-5f6a-9b0c-1d2e3f4a5b6c"
  # Adjustment packs
  @adjustment_to_journal_policy_id "a3b4c5d6-e7f8-6a7b-0c1d-2e3f4a5b6c7d"
  @payout_reversal_to_journal_policy_id "b4c5d6e7-f8a9-7b8c-1d2e-3f4a5b6c7d8e"
  # Bank feed packs
  @bank_transaction_to_journal_policy_id "c5d6e7f8-a9b0-8c9d-2e3f-4a5b6c7d8e9f"
  # Expense packs
  @expense_to_journal_policy_id "d6e7f8a9-b0c1-9d0e-3f4a-5b6c7d8e9f0a"
  # Income packs
  @income_to_journal_policy_id "e7f8a9b0-c1d2-0e1f-4a5b-6c7d8e9f0a1b"
  # Bank transfer packs
  @bank_transfer_to_journal_policy_id "f8a9b0c1-d2e3-1f2a-5b6c-7d8e9f0a1b2c"
  # Deposit packs
  @deposit_to_journal_policy_id "a9b0c1d2-e3f4-2a3b-6c7d-8e9f0a1b2c3d"
  @fx_revaluation_to_journal_policy_id "b0c1d2e3-f4a5-4b6c-8d9e-0f1a2b3c4d5e"

  # Module mapping for built-in policies
  @builtin_modules %{
    # AR packs
    @invoice_to_journal_policy_id => Backfill.Policies.InvoicePack,
    @payment_to_journal_policy_id => Backfill.Policies.PaymentPack,
    @credit_memo_to_journal_policy_id => Backfill.Policies.CreditMemoPack,
    @refund_receipt_to_journal_policy_id => Backfill.Policies.RefundReceiptPack,
    @sales_receipt_to_journal_policy_id => Backfill.Policies.SalesReceiptPack,
    # AP packs
    @vendor_bill_to_journal_policy_id => Backfill.Policies.VendorBillPack,
    @bill_payment_to_journal_policy_id => Backfill.Policies.BillPaymentPack,
    @vendor_credit_to_journal_policy_id => Backfill.Policies.VendorCreditPack,
    # Stripe-specific packs
    @payout_to_journal_policy_id => Backfill.Policies.PayoutPack,
    @stripe_fee_to_journal_policy_id => Backfill.Policies.StripeFeePack,
    @dispute_to_journal_policy_id => Backfill.Policies.DisputePack,
    @transfer_to_journal_policy_id => Backfill.Policies.TransferPack,
    # Adjustment packs
    @adjustment_to_journal_policy_id => Backfill.Policies.AdjustmentPack,
    @payout_reversal_to_journal_policy_id => Backfill.Policies.PayoutReversalPack,
    # Bank feed packs
    @bank_transaction_to_journal_policy_id => Backfill.Policies.BankTransactionPack,
    # Expense packs
    @expense_to_journal_policy_id => Backfill.Policies.ExpensePack,
    # Income packs
    @income_to_journal_policy_id => Backfill.Policies.IncomePack,
    # Bank transfer packs
    @bank_transfer_to_journal_policy_id => Backfill.Policies.BankTransferPack,
    # Deposit packs
    @deposit_to_journal_policy_id => Backfill.Policies.DepositPack,
    @fx_revaluation_to_journal_policy_id => Backfill.Policies.FxRevaluationPack
  }

  @doc """
  Returns all policies applicable to a given canonical document, ordered by priority.

  For a tenant with custom policies in the database, queries and orders by priority.
  Falls back to built-in policies when no tenant-specific policies exist.

  Returns a list of policy metadata maps with `:id`, `:module`, `:priority`, and `:exclusive` keys.
  """
  def list_applicable_to_document(document, opts \\ [])

  def list_applicable_to_document(%{document_type: doc_type, tenant_id: tenant_id}, opts)
      when is_binary(tenant_id) do
    case Repo.with_tenant(tenant_id, fn -> list_tenant_policies(tenant_id, doc_type, opts) end) do
      [] -> builtin_policies_for_type(doc_type)
      policies -> policies
    end
  end

  def list_applicable_to_document(%{document_type: doc_type}, _opts) do
    builtin_policies_for_type(doc_type)
  end

  def list_applicable_to_document(_document, _opts), do: []

  @doc """
  Returns policies ordered by priority, filtering out those blocked by exclusive policies.

  This handles the conflict resolution logic:
  - Returns policies in priority order (lowest first)
  - Stops at the first exclusive policy (includes that policy)
  - Emits telemetry when policies are skipped due to exclusivity
  """
  def resolve_conflicts(policies, document) do
    {applicable, skipped} = split_at_exclusive(policies)

    if skipped != [] do
      emit_conflict_telemetry(document, applicable, skipped)
    end

    applicable
  end

  @doc """
  Looks up a policy module by UUID.

  For built-in policies, returns the hardcoded module.
  For custom policies, returns a dynamic executor (future: DSL interpreter).
  """
  def get_policy(policy_id) when is_binary(policy_id) do
    case Map.get(@builtin_modules, policy_id) do
      nil -> {:error, :policy_not_found}
      module -> {:ok, module}
    end
  end

  def get_policy(_), do: {:error, :policy_not_found}

  @doc "Resolves a captured policy module name without creating atoms from manifest data."
  @spec module_from_name(String.t()) :: {:ok, module()} | {:error, :policy_module_not_found}
  def module_from_name(name) when is_binary(name) do
    @builtin_modules
    |> Map.values()
    |> Enum.uniq()
    |> Enum.find(&(inspect(&1) == name))
    |> case do
      nil -> {:error, :policy_module_not_found}
      module -> {:ok, module}
    end
  end

  def module_from_name(_name), do: {:error, :policy_module_not_found}

  @doc """
  Returns the default invoice to journal policy ID.
  """
  def invoice_to_journal_policy_id, do: @invoice_to_journal_policy_id

  # Private functions

  defp list_tenant_policies(tenant_id, doc_type, _opts) do
    AccountingPolicy
    |> where([p], p.tenant_id == ^tenant_id)
    |> where([p], p.status == "active")
    |> filter_by_document_type(doc_type)
    |> order_by([p], asc: p.priority, asc: p.inserted_at)
    |> Repo.all()
    |> Enum.map(&policy_to_meta/1)
    # Filter out policies without working modules (custom/template policies
    # without DSL implementation yet). This ensures we fall back to builtin
    # policies when tenant policies can't actually execute.
    |> Enum.filter(& &1.module)
  end

  defp filter_by_document_type(query, doc_type) do
    # Policies can specify applicable document types in policy_config
    # For now, category-based matching: "invoice" -> "saas" or "ecommerce"
    categories = document_type_to_categories(doc_type)

    if categories == [] do
      # No category filter - match all
      query
    else
      where(query, [p], p.category in ^categories or is_nil(p.category))
    end
  end

  defp document_type_to_categories(doc_type)
       when doc_type in [
              # AR document types
              "invoice",
              "finance.invoice",
              "payment",
              "finance.payment",
              "credit_memo",
              "finance.credit_memo",
              "refund_receipt",
              "finance.refund_receipt",
              "sales_receipt",
              "finance.sales_receipt",
              # AP document types
              "vendor_bill",
              "finance.vendor_bill",
              "bill_payment",
              "finance.bill_payment",
              "vendor_credit",
              "finance.vendor_credit",
              # Stripe-specific types
              "payout",
              "finance.payout",
              "stripe.payout",
              "stripe_fee",
              "finance.stripe_fee",
              "stripe.fee",
              "dispute",
              "finance.dispute",
              "stripe.dispute",
              "transfer",
              "finance.transfer",
              "stripe.transfer",
              "payout_reversal",
              "finance.payout_reversal",
              "stripe.payout_reversal",
              # Adjustment types
              "adjustment",
              "finance.adjustment",
              # Bank feed types
              "bank_transaction",
              "finance.bank_transaction",
              # Expense types
              "expense",
              "finance.expense",
              # Income / Sales Receipt (manual) types
              "income",
              "finance.income",
              "finance.sales_receipt.manual",
              # Bank transfer types
              "bank_transfer",
              "finance.bank_transfer",
              # Deposit types
              "deposit",
              "finance.deposit",
              # Internal period-end monetary revaluation
              "fx_revaluation"
            ] do
    ["saas", "ecommerce", "fintech", "marketplace"]
  end

  defp document_type_to_categories(_), do: []

  defp policy_to_meta(%AccountingPolicy{} = policy) do
    module = resolve_policy_module(policy)

    %{
      id: policy.id,
      module: module,
      priority: policy.priority,
      exclusive: policy.exclusive,
      name: policy.name,
      policy_config: policy.policy_config
    }
  end

  defp resolve_policy_module(%{is_template: true, template_key: key}) when is_binary(key) do
    # Built-in template policies map to modules
    case key do
      "invoice_to_journal" -> Backfill.Policies.InvoicePack
      _ -> nil
    end
  end

  defp resolve_policy_module(%{policy_code: code}) when is_binary(code) and code != "" do
    # Future: DSL interpreter for custom policy code
    nil
  end

  defp resolve_policy_module(_), do: nil

  defp builtin_policies_for_type(doc_type) when doc_type in ["invoice", "finance.invoice"] do
    [
      %{
        id: @invoice_to_journal_policy_id,
        module: Backfill.Policies.InvoicePack,
        priority: 100,
        exclusive: false,
        name: "Invoice to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type) when doc_type in ["payment", "finance.payment"] do
    [
      %{
        id: @payment_to_journal_policy_id,
        module: Backfill.Policies.PaymentPack,
        priority: 100,
        exclusive: false,
        name: "Payment to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["credit_memo", "finance.credit_memo"] do
    [
      %{
        id: @credit_memo_to_journal_policy_id,
        module: Backfill.Policies.CreditMemoPack,
        priority: 100,
        exclusive: false,
        name: "Credit Memo to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["refund_receipt", "finance.refund_receipt"] do
    [
      %{
        id: @refund_receipt_to_journal_policy_id,
        module: Backfill.Policies.RefundReceiptPack,
        priority: 100,
        exclusive: false,
        name: "Refund Receipt to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["sales_receipt", "finance.sales_receipt"] do
    [
      %{
        id: @sales_receipt_to_journal_policy_id,
        module: Backfill.Policies.SalesReceiptPack,
        priority: 100,
        exclusive: false,
        name: "Sales Receipt to Journal (Built-in)"
      }
    ]
  end

  # AP packs
  defp builtin_policies_for_type(doc_type)
       when doc_type in ["vendor_bill", "finance.vendor_bill"] do
    [
      %{
        id: @vendor_bill_to_journal_policy_id,
        module: Backfill.Policies.VendorBillPack,
        priority: 100,
        exclusive: false,
        name: "Vendor Bill to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["bill_payment", "finance.bill_payment"] do
    [
      %{
        id: @bill_payment_to_journal_policy_id,
        module: Backfill.Policies.BillPaymentPack,
        priority: 100,
        exclusive: false,
        name: "Bill Payment to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["vendor_credit", "finance.vendor_credit"] do
    [
      %{
        id: @vendor_credit_to_journal_policy_id,
        module: Backfill.Policies.VendorCreditPack,
        priority: 100,
        exclusive: false,
        name: "Vendor Credit to Journal (Built-in)"
      }
    ]
  end

  # Stripe-specific packs
  defp builtin_policies_for_type(doc_type)
       when doc_type in ["payout", "finance.payout", "stripe.payout"] do
    [
      %{
        id: @payout_to_journal_policy_id,
        module: Backfill.Policies.PayoutPack,
        priority: 100,
        exclusive: false,
        name: "Payout to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["stripe_fee", "finance.stripe_fee", "stripe.fee"] do
    [
      %{
        id: @stripe_fee_to_journal_policy_id,
        module: Backfill.Policies.StripeFeePack,
        priority: 100,
        exclusive: false,
        name: "Stripe Fee to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["dispute", "finance.dispute", "stripe.dispute"] do
    [
      %{
        id: @dispute_to_journal_policy_id,
        module: Backfill.Policies.DisputePack,
        priority: 100,
        exclusive: false,
        name: "Dispute to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["transfer", "finance.transfer", "stripe.transfer"] do
    [
      %{
        id: @transfer_to_journal_policy_id,
        module: Backfill.Policies.TransferPack,
        priority: 100,
        exclusive: false,
        name: "Transfer to Journal (Built-in)"
      }
    ]
  end

  # Adjustment packs
  defp builtin_policies_for_type(doc_type)
       when doc_type in ["adjustment", "finance.adjustment"] do
    [
      %{
        id: @adjustment_to_journal_policy_id,
        module: Backfill.Policies.AdjustmentPack,
        priority: 100,
        exclusive: false,
        name: "Adjustment to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(doc_type)
       when doc_type in ["payout_reversal", "finance.payout_reversal", "stripe.payout_reversal"] do
    [
      %{
        id: @payout_reversal_to_journal_policy_id,
        module: Backfill.Policies.PayoutReversalPack,
        priority: 100,
        exclusive: false,
        name: "Payout Reversal to Journal (Built-in)"
      }
    ]
  end

  # Bank feed packs
  defp builtin_policies_for_type(doc_type)
       when doc_type in ["bank_transaction", "finance.bank_transaction"] do
    [
      %{
        id: @bank_transaction_to_journal_policy_id,
        module: Backfill.Policies.BankTransactionPack,
        priority: 100,
        exclusive: false,
        name: "Bank Transaction to Journal (Built-in)"
      }
    ]
  end

  # Expense packs
  defp builtin_policies_for_type(doc_type)
       when doc_type in ["expense", "finance.expense"] do
    [
      %{
        id: @expense_to_journal_policy_id,
        module: Backfill.Policies.ExpensePack,
        priority: 100,
        exclusive: false,
        name: "Expense to Journal (Built-in)"
      }
    ]
  end

  # Sales Receipt (manual) packs - for bank-imported deposits
  defp builtin_policies_for_type(doc_type)
       when doc_type in ["income", "finance.income", "finance.sales_receipt.manual"] do
    [
      %{
        id: @income_to_journal_policy_id,
        module: Backfill.Policies.IncomePack,
        priority: 100,
        exclusive: false,
        name: "Sales Receipt (Manual) to Journal (Built-in)"
      }
    ]
  end

  # Bank transfer packs
  defp builtin_policies_for_type(doc_type)
       when doc_type in ["bank_transfer", "finance.bank_transfer"] do
    [
      %{
        id: @bank_transfer_to_journal_policy_id,
        module: Backfill.Policies.BankTransferPack,
        priority: 100,
        exclusive: false,
        name: "Bank Transfer to Journal (Built-in)"
      }
    ]
  end

  # Deposit packs
  defp builtin_policies_for_type(doc_type)
       when doc_type in ["deposit", "finance.deposit"] do
    [
      %{
        id: @deposit_to_journal_policy_id,
        module: Backfill.Policies.DepositPack,
        priority: 100,
        exclusive: false,
        name: "Deposit to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type("fx_revaluation") do
    [
      %{
        id: @fx_revaluation_to_journal_policy_id,
        module: Backfill.Policies.FxRevaluationPack,
        priority: 100,
        exclusive: true,
        name: "FX Revaluation to Journal (Built-in)"
      }
    ]
  end

  defp builtin_policies_for_type(_), do: []

  defp split_at_exclusive(policies) do
    # Split at first exclusive policy, including it in the first part
    case Enum.find_index(policies, &Map.get(&1, :exclusive, false)) do
      nil -> {policies, []}
      index -> Enum.split(policies, index + 1)
    end
  end

  defp emit_conflict_telemetry(document, applicable, skipped) do
    :telemetry.execute(
      [:backfill, :policy, :conflict],
      %{skipped_count: length(skipped)},
      %{
        document_id: Map.get(document, :id),
        document_type: Map.get(document, :document_type),
        tenant_id: Map.get(document, :tenant_id),
        applicable_policies: Enum.map(applicable, & &1.id),
        skipped_policies: Enum.map(skipped, & &1.id),
        exclusive_policy_id: List.last(applicable)[:id]
      }
    )
  end
end
