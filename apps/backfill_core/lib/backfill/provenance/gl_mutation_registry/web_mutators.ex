# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.GlMutationRegistry.WebMutators do
  @moduledoc "Reviewed REST and LiveView commands for each GL resource."

  alias BackfillWeb.Canonical.ApplyCreditLive
  alias BackfillWeb.Canonical.ApplyVendorCreditLive
  alias BackfillWeb.Canonical.BankTransferLive
  alias BackfillWeb.Canonical.BillPaymentLive
  alias BackfillWeb.Canonical.CreditMemoLive
  alias BackfillWeb.Canonical.DepositLive
  alias BackfillWeb.Canonical.PaymentLive
  alias BackfillWeb.Canonical.RefundReceiptLive
  alias BackfillWeb.Canonical.SalesReceiptLive
  alias BackfillWeb.Canonical.VendorBillLive
  alias BackfillWeb.Canonical.VendorCreditLive

  def sales_receipt_rest_mutators do
    [
      rest("POST", "/v1/sales_receipts", :create),
      rest("PUT", "/v1/sales_receipts/:id", :update),
      rest("DELETE", "/v1/sales_receipts/:id", :delete),
      rest("POST", "/v1/sales_receipts/:id/submit", :submit),
      rest("POST", "/v1/sales_receipts/:id/approve", :approve),
      rest("POST", "/v1/sales_receipts/:id/reject", :reject),
      rest("POST", "/v1/sales_receipts/:id/void", :void)
    ]
  end

  def sales_receipt_live_view_mutators do
    [
      live("save", :create, SalesReceiptLive, :process),
      live("save", :update, SalesReceiptLive, :process),
      live("submit_sales_receipt", :submit, SalesReceiptLive, :perform_action),
      live("submit_sales_receipt", :post, SalesReceiptLive, :post),
      live("approve_sales_receipt", :approve, SalesReceiptLive, :perform_action),
      live("reject_sales_receipt", :reject, SalesReceiptLive, :perform_action)
    ]
  end

  def credit_memo_rest_mutators do
    [
      rest("POST", "/v1/credit_memos", :create),
      rest("PUT", "/v1/credit_memos/:id", :update),
      rest("DELETE", "/v1/credit_memos/:id", :delete),
      rest("POST", "/v1/credit_memos/:id/submit", :submit),
      rest("POST", "/v1/credit_memos/:id/approve", :approve),
      rest("POST", "/v1/credit_memos/:id/reject", :reject),
      rest("POST", "/v1/credit_memos/:id/void", :void)
    ]
  end

  def credit_memo_live_view_mutators do
    [
      live("save", :create, CreditMemoLive, :process),
      live("save", :update, CreditMemoLive, :process),
      live("submit_credit_memo", :submit, CreditMemoLive, :perform_action),
      live("submit_credit_memo", :post, CreditMemoLive, :post),
      live("approve_credit_memo", :approve, CreditMemoLive, :perform_action),
      live("reject_credit_memo", :reject, CreditMemoLive, :perform_action),
      live("void_credit_memo", :void, CreditMemoLive, :perform_action),
      live("delete_credit_memo", :delete, CreditMemoLive, :perform_action),
      live("confirm_bulk_action", :bulk_void, CreditMemoLive, :perform_bulk_action),
      live("apply_credit", :apply, ApplyCreditLive, :apply_credit),
      live("unapply", :unapply, ApplyCreditLive, :unapply_credit)
    ]
  end

  def refund_receipt_rest_mutators do
    [
      rest("POST", "/v1/refund_receipts", :create),
      rest("PUT", "/v1/refund_receipts/:id", :update),
      rest("DELETE", "/v1/refund_receipts/:id", :delete)
    ]
  end

  def refund_receipt_live_view_mutators do
    [
      live("save", :create, RefundReceiptLive, :process),
      live("save", :update, RefundReceiptLive, :process),
      live("complete_refund", :complete, RefundReceiptLive, :perform_action),
      live("cancel_refund", :void, RefundReceiptLive, :perform_action)
    ]
  end

  def payment_rest_mutators do
    [
      rest("POST", "/v1/payments", :create),
      rest("POST", "/v1/payments/:id/confirm", :confirm, :complete)
    ]
  end

  def payment_live_view_mutators do
    [
      live("save", :create, PaymentLive.Form, :process, :handle_save),
      live("save", :update, PaymentLive.Form, :process, :handle_save),
      live("void_payment", :void, PaymentLive, :perform_action),
      live("delete_payment", :delete, PaymentLive, :perform_action),
      live(
        "save_bulk_deposit_assignment",
        :bulk_assign_deposit_account,
        PaymentLive.Data,
        :perform_bulk_action,
        :handle_save_bulk_deposit_assignment
      )
    ]
  end

  def vendor_bill_rest_mutators do
    [
      rest("POST", "/v1/vendor_bills", :create),
      rest("PUT", "/v1/vendor_bills/:id", :update),
      rest("DELETE", "/v1/vendor_bills/:id", :delete),
      rest("POST", "/v1/vendor_bills/:id/submit", :submit),
      rest("POST", "/v1/vendor_bills/:id/approve", :approve),
      rest("POST", "/v1/vendor_bills/:id/reject", :reject),
      rest("POST", "/v1/vendor_bills/:id/void", :void)
    ]
  end

  def vendor_bill_live_view_mutators do
    [
      live("save", :create, VendorBillLive, :process),
      live("save", :update, VendorBillLive, :process),
      live("submit_bill", :submit, VendorBillLive, :process),
      live("submit_bill", :post, VendorBillLive, :process),
      live("approve_bill", :approve, VendorBillLive, :process),
      live("reject_bill", :reject, VendorBillLive, :process),
      live("void_bill", :void, VendorBillLive, :process)
    ]
  end

  def vendor_credit_rest_mutators do
    [
      rest("POST", "/v1/vendor_credits", :create),
      rest("PUT", "/v1/vendor_credits/:id", :update),
      rest("DELETE", "/v1/vendor_credits/:id", :delete)
    ]
  end

  def vendor_credit_live_view_mutators do
    [
      live("save", :create, VendorCreditLive, :process),
      live("save", :update, VendorCreditLive, :process),
      live("submit_vendor_credit", :submit, VendorCreditLive, :perform_action),
      live("submit_vendor_credit", :post, VendorCreditLive, :post),
      live("approve_vendor_credit", :approve, VendorCreditLive, :perform_action),
      live("reject_vendor_credit", :reject, VendorCreditLive, :perform_action),
      live("void_vendor_credit", :void, VendorCreditLive, :perform_action),
      live("delete_vendor_credit", :delete, VendorCreditLive, :perform_action),
      live("confirm_bulk_action", :bulk_void, VendorCreditLive, :perform_bulk_action),
      live("apply_credit", :apply, ApplyVendorCreditLive, :apply_credit),
      live("unapply", :unapply, ApplyVendorCreditLive, :unapply_credit)
    ]
  end

  def bill_payment_rest_mutators do
    [
      rest("POST", "/v1/bill_payments", :create),
      rest("PUT", "/v1/bill_payments/:id", :update),
      rest("DELETE", "/v1/bill_payments/:id", :delete)
    ]
  end

  def bill_payment_live_view_mutators do
    [
      live("save", :create, BillPaymentLive.Form, :process, :handle_save)
    ]
  end

  def deposit_rest_mutators do
    [
      rest("POST", "/v1/deposits", :create),
      rest("PUT", "/v1/deposits/:id", :update),
      rest("PUT", "/v1/deposits/:id", :update, :void),
      rest("DELETE", "/v1/deposits/:id", :delete)
    ]
  end

  def bank_transfer_rest_mutators do
    [
      rest("POST", "/v1/bank_transfers", :create),
      rest("PUT", "/v1/bank_transfers/:id", :update),
      rest("DELETE", "/v1/bank_transfers/:id", :delete)
    ]
  end

  def deposit_live_view_mutators do
    [
      live("save", :create, DepositLive, :process),
      live("save", :update, DepositLive, :process),
      live("save", :void, DepositLive, :perform_action)
    ]
  end

  def bank_transfer_live_view_mutators do
    [
      live("save", :create, BankTransferLive, :process),
      live("save", :update, BankTransferLive, :process),
      live("approve_transfer", :approve, BankTransferLive, :perform_action),
      live("void_transfer", :void, BankTransferLive, :perform_action),
      live("confirm_bulk_action", :bulk_approve, BankTransferLive, :perform_bulk_action),
      live("confirm_bulk_action", :bulk_void, BankTransferLive, :perform_bulk_action)
    ]
  end

  defp rest(method, path, action), do: rest(method, path, action, action)

  defp rest(method, path, controller_action, provenance_action) do
    %{
      method: method,
      path: path,
      controller_action: controller_action,
      provenance_action: provenance_action
    }
  end

  defp live(event, action, module, workflow_function, function \\ :handle_event) do
    %{
      event: event,
      action: action,
      module: module,
      function: function,
      workflow_function: workflow_function
    }
  end
end
