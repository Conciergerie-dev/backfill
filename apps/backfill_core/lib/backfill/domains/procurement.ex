# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domains.Procurement do
  @moduledoc """
  Domain for procurement and accounts payable resources.

  Includes vendor bills, bill payments, purchase orders, sales orders,
  credit memos, refund receipts, and inventory adjustments.
  """
  use Ash.Domain, otp_app: :backfill_core

  authorization do
    authorize(:when_requested)
  end

  resources do
    # ── Accounts Payable ───────────────────────────────────────────────

    resource Backfill.Resources.Finance.VendorBill do
      define(:get_canonical_vendor_bill, action: :read, get_by: [:id])
      define(:list_canonical_vendor_bills, action: :read)
      define(:submit_vendor_bill, action: :submit_for_approval)
      define(:approve_vendor_bill, action: :approve)
      define(:reject_vendor_bill, action: :reject)
      define(:void_vendor_bill, action: :void)
      define(:upgrade_vendor_bill_proof, action: :upgrade_proof)
    end

    resource Backfill.Resources.Finance.BillPayment do
      define(:get_canonical_bill_payment, action: :read, get_by: [:id])
      define(:list_canonical_bill_payments, action: :read)
    end

    # ── Sales Pipeline ────────────────────────────────────────────────

    resource Backfill.Resources.Finance.Quote do
      define(:create_canonical_quote, action: :ingest)
      define(:get_canonical_quote, action: :read, get_by: [:id])
      define(:list_canonical_quotes, action: :read)
      define(:create_quote, action: :create)
      define(:update_quote, action: :update)
      define(:submit_quote, action: :submit_for_approval)
      define(:approve_quote, action: :approve)
      define(:reject_quote, action: :reject)
      define(:void_quote, action: :void)
      define(:send_quote, action: :send_quote)
      define(:accept_quote, action: :accept)
      define(:expire_quote, action: :expire)
    end

    resource Backfill.Resources.Finance.SalesOrder do
      define(:create_canonical_sales_order, action: :ingest)
      define(:get_canonical_sales_order, action: :read, get_by: [:id])
      define(:list_canonical_sales_orders, action: :read)
    end

    resource Backfill.Resources.Finance.CreditMemo do
      define(:get_canonical_credit_memo, action: :read, get_by: [:id])
      define(:list_canonical_credit_memos, action: :read)
      define(:submit_credit_memo, action: :submit_for_approval)
      define(:approve_credit_memo, action: :approve)
      define(:reject_credit_memo, action: :reject)
      define(:void_credit_memo, action: :void)
    end

    resource Backfill.Resources.Finance.RefundReceipt do
      define(:create_canonical_refund_receipt, action: :ingest)
      define(:get_canonical_refund_receipt, action: :read, get_by: [:id])
      define(:list_canonical_refund_receipts, action: :read)
    end

    resource Backfill.Resources.Finance.PurchaseOrder do
      define(:create_canonical_purchase_order, action: :ingest)
      define(:get_canonical_purchase_order, action: :read, get_by: [:id])
      define(:list_canonical_purchase_orders, action: :read)
      define(:create_purchase_order, action: :create)
      define(:update_purchase_order, action: :update)
      define(:submit_purchase_order, action: :submit_for_approval)
      define(:approve_purchase_order, action: :approve)
      define(:reject_purchase_order, action: :reject)
      define(:void_purchase_order, action: :void)
    end

    resource Backfill.Resources.Finance.ItemReceipt do
      define(:create_canonical_item_receipt, action: :ingest)
      define(:get_canonical_item_receipt, action: :read, get_by: [:id])
      define(:list_canonical_item_receipts, action: :read)
    end

    resource Backfill.Resources.Finance.VendorCredit do
      define(:create_canonical_vendor_credit, action: :ingest)
      define(:get_canonical_vendor_credit, action: :read, get_by: [:id])
      define(:list_canonical_vendor_credits, action: :read)
      define(:create_vendor_credit, action: :create)
      define(:update_vendor_credit, action: :update)
      define(:submit_vendor_credit, action: :submit_for_approval)
      define(:approve_vendor_credit, action: :approve)
      define(:reject_vendor_credit, action: :reject)
      define(:void_vendor_credit, action: :void)
    end

    resource Backfill.Resources.Finance.InventoryAdjustment do
      define(:create_canonical_inventory_adjustment, action: :ingest)
      define(:get_canonical_inventory_adjustment, action: :read, get_by: [:id])
      define(:list_canonical_inventory_adjustments, action: :read)
    end
  end
end
