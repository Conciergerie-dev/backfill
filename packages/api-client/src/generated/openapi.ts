// Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only
// Generated from Backfill OpenAPI 1.0.0.
// Do not edit by hand. Run: pnpm --filter @backfill-io/api-client generate


export interface Components {
  schemas: {
    AccountInput: {
      active?: boolean;
      code?: string;
      description?: string;
      name: string;
      parent_name?: string;
      slot?: string;
      sub_type?: string;
      subsidiary_id?: string;
      type: "asset" | "liability" | "equity" | "revenue" | "expense";
    };
    AccountRecord: {
      account_id?: string;
      active?: boolean;
      code?: string;
      created_at?: string;
      description?: string;
      name: string;
      parent_name?: string;
      slot?: string;
      sub_type?: string;
      subsidiary_id?: string;
      type: "asset" | "liability" | "equity" | "revenue" | "expense";
      updated_at?: string;
    };
    AccountUpdateInput: {
      active?: boolean;
      code?: string;
      description?: string;
      name?: string;
      parent_name?: string;
      slot?: string;
      sub_type?: string;
      subsidiary_id?: string;
      type?: "asset" | "liability" | "equity" | "revenue" | "expense";
    };
    BankAccountInput: {
      account_type?: "checking" | "savings" | "credit_card" | "money_market" | "other";
      available_balance?: string;
      balance_as_of?: string;
      currency?: string;
      current_balance?: string;
      gl_account_code?: string;
      gl_account_id?: string;
      institution_name?: string;
      last_import_at?: string;
      last_transaction_date?: string;
      mask?: string;
      metadata?: Record<string, unknown>;
      name: string;
      status?: "active" | "inactive" | "closed";
    };
    BankAccountRecord: {
      account_type?: "checking" | "savings" | "credit_card" | "money_market" | "other";
      available_balance?: string;
      balance_as_of?: string;
      bank_account_id?: string;
      created_at?: string;
      currency?: string;
      current_balance?: string;
      gl_account_code?: string;
      gl_account_id?: string;
      institution_name?: string;
      last_import_at?: string;
      last_transaction_date?: string;
      mask?: string;
      metadata?: Record<string, unknown>;
      name: string;
      status?: "active" | "inactive" | "closed";
      updated_at?: string;
    };
    BankAccountUpdateInput: {
      account_type?: "checking" | "savings" | "credit_card" | "money_market" | "other";
      available_balance?: string;
      balance_as_of?: string;
      currency?: string;
      current_balance?: string;
      gl_account_code?: string;
      gl_account_id?: string;
      institution_name?: string;
      last_import_at?: string;
      last_transaction_date?: string;
      mask?: string;
      metadata?: Record<string, unknown>;
      name?: string;
      status?: "active" | "inactive" | "closed";
    };
    BankTransactionInput: {
      amount: string;
      bank_account_id: string;
      category?: string;
      check_number?: string;
      currency?: string;
      customer_id?: string;
      description?: string;
      expense_account_code?: string;
      expense_account_id?: string;
      merchant_name?: string;
      metadata?: Record<string, unknown>;
      posted_at: string;
      reference_number?: string;
      revenue_account_code?: string;
      revenue_account_id?: string;
      running_balance?: string;
      status?: "pending" | "posted" | "reconciled" | "excluded";
      transaction_type?: "expense" | "deposit" | "transfer_in" | "transfer_out" | "bank_fee" | "refund" | "credit_card_charge" | "credit_card_payment" | "credit_card_credit" | "invoice_payment" | "bill_payment";
      transfer_account_code?: string;
      transfer_account_id?: string;
      vendor_id?: string;
    };
    BankTransactionRecord: {
      amount: string;
      bank_account_id: string;
      category?: string;
      check_number?: string;
      created_at?: string;
      currency?: string;
      customer_id?: string;
      description?: string;
      expense_account_code?: string;
      expense_account_id?: string;
      merchant_name?: string;
      metadata?: Record<string, unknown>;
      posted_at: string;
      reference_number?: string;
      revenue_account_code?: string;
      revenue_account_id?: string;
      running_balance?: string;
      status?: "pending" | "posted" | "reconciled" | "excluded";
      transaction_id?: string;
      transaction_type?: "expense" | "deposit" | "transfer_in" | "transfer_out" | "bank_fee" | "refund" | "credit_card_charge" | "credit_card_payment" | "credit_card_credit" | "invoice_payment" | "bill_payment";
      transfer_account_code?: string;
      transfer_account_id?: string;
      updated_at?: string;
      vendor_id?: string;
    };
    BankTransactionUpdateInput: {
      amount?: string;
      bank_account_id?: string;
      category?: string;
      check_number?: string;
      currency?: string;
      customer_id?: string;
      description?: string;
      expense_account_code?: string;
      expense_account_id?: string;
      merchant_name?: string;
      metadata?: Record<string, unknown>;
      posted_at?: string;
      reference_number?: string;
      revenue_account_code?: string;
      revenue_account_id?: string;
      running_balance?: string;
      status?: "pending" | "posted" | "reconciled" | "excluded";
      transaction_type?: "expense" | "deposit" | "transfer_in" | "transfer_out" | "bank_fee" | "refund" | "credit_card_charge" | "credit_card_payment" | "credit_card_credit" | "invoice_payment" | "bill_payment";
      transfer_account_code?: string;
      transfer_account_id?: string;
      vendor_id?: string;
    };
    BankTransferInput: {
      amount: string;
      currency: string;
      from_account_id: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      to_account_id: string;
      transfer_date: string;
      transfer_number?: string;
    };
    BankTransferRecord: {
      amount: string;
      approved_at?: string;
      approved_by?: string;
      created_at?: string;
      currency: string;
      destination_amount?: string;
      destination_currency?: string;
      dimensions?: Record<string, unknown>;
      exchange_rate?: string;
      from_account_code?: string;
      from_account_id: string;
      id?: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      residual_account_id?: string;
      residual_type?: "fx" | "fee";
      source_id: string;
      source_system: string;
      status: "draft" | "approved" | "void";
      to_account_code?: string;
      to_account_id: string;
      transfer_date: string;
      transfer_number?: string;
      updated_at?: string;
    };
    BankTransferUpdateInput: {
      amount?: string;
      currency?: string;
      from_account_id?: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      to_account_id?: string;
      transfer_date?: string;
      transfer_number?: string;
    };
    BillPaymentInput: {
      allocations?: Array<{
        allocated_on?: string;
        allocation_id?: string;
        amount: string;
        bill_id: string;
        document_amount?: string;
        document_currency?: string;
        final_allocation?: boolean;
        historical_rate?: string;
        historical_rate_date?: string;
        historical_rate_metadata?: Record<string, unknown>;
        historical_rate_source?: string;
        operational_adjustments?: Array<{
          account_id: string;
          exchange_rate: string;
          exchange_rate_date: string;
          exchange_rate_metadata?: Record<string, unknown>;
          exchange_rate_source: string;
          functional_amount: string;
          side: "debit" | "credit";
          transaction_amount: string;
          transaction_currency: string;
          type: "fee" | "discount" | "write_off" | "refund" | "overpayment";
        }>;
        original_document_amount?: string;
        original_functional_carrying_amount?: string;
        previously_applied_document_amount?: string;
        previously_relieved_functional_amount?: string;
        settlement_amount?: string;
        settlement_currency?: string;
      }>;
      amount: string;
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      bill_id?: string;
      currency: string;
      form_1099_type?: string;
      is_1099_eligible?: boolean;
      metadata?: Record<string, unknown>;
      payment_date?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      payment_number?: string;
      status?: "pending" | "completed" | "void";
      vendor_id: string;
    };
    BillPaymentRecord: {
      allocations?: Array<{
        allocated_on?: string;
        allocation_id?: string;
        amount: string;
        bill_id: string;
        document_amount?: string;
        document_currency?: string;
        final_allocation?: boolean;
        historical_rate?: string;
        historical_rate_date?: string;
        historical_rate_metadata?: Record<string, unknown>;
        historical_rate_source?: string;
        operational_adjustments?: Array<{
          account_id: string;
          exchange_rate: string;
          exchange_rate_date: string;
          exchange_rate_metadata?: Record<string, unknown>;
          exchange_rate_source: string;
          functional_amount: string;
          side: "debit" | "credit";
          transaction_amount: string;
          transaction_currency: string;
          type: "fee" | "discount" | "write_off" | "refund" | "overpayment";
        }>;
        original_document_amount?: string;
        original_functional_carrying_amount?: string;
        previously_applied_document_amount?: string;
        previously_relieved_functional_amount?: string;
        settlement_amount?: string;
        settlement_currency?: string;
      }>;
      amount: string;
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      bill_id?: string;
      connection_id?: string;
      created_at?: string;
      currency: string;
      form_1099_type?: string;
      is_1099_eligible?: boolean;
      metadata?: Record<string, unknown>;
      payment_date?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      payment_number?: string;
      source_id: string;
      source_system: string;
      status: "pending" | "completed" | "void";
      updated_at?: string;
      vendor_id: string;
    };
    BillPaymentUpdateInput: {
      allocations?: Array<{
        allocated_on?: string;
        allocation_id?: string;
        amount: string;
        bill_id: string;
        document_amount?: string;
        document_currency?: string;
        final_allocation?: boolean;
        historical_rate?: string;
        historical_rate_date?: string;
        historical_rate_metadata?: Record<string, unknown>;
        historical_rate_source?: string;
        operational_adjustments?: Array<{
          account_id: string;
          exchange_rate: string;
          exchange_rate_date: string;
          exchange_rate_metadata?: Record<string, unknown>;
          exchange_rate_source: string;
          functional_amount: string;
          side: "debit" | "credit";
          transaction_amount: string;
          transaction_currency: string;
          type: "fee" | "discount" | "write_off" | "refund" | "overpayment";
        }>;
        original_document_amount?: string;
        original_functional_carrying_amount?: string;
        previously_applied_document_amount?: string;
        previously_relieved_functional_amount?: string;
        settlement_amount?: string;
        settlement_currency?: string;
      }>;
      amount?: string;
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      bill_id?: string;
      currency?: string;
      form_1099_type?: string;
      is_1099_eligible?: boolean;
      metadata?: Record<string, unknown>;
      payment_date?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      payment_number?: string;
      status?: "pending" | "completed" | "void";
      vendor_id?: string;
    };
    CreditMemoInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected";
      currency: string;
      customer_id?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      issued_at?: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        invoice_line_ref?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        reason_code?: string;
        return_quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      reason_code?: string;
      status: "open";
      total_amount: string;
    };
    CreditMemoRecord: {
      applied_at?: string;
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      connection_id?: string;
      created_at?: string;
      currency: string;
      customer_id?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      id?: string;
      invoice_id?: string;
      issued_at?: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        invoice_line_ref?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        reason_code?: string;
        return_quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      reason_code?: string;
      refunded_at?: string;
      source_id: string;
      source_system: string;
      status: "open" | "partially_applied" | "applied" | "void";
      total_amount: string;
      updated_at?: string;
    };
    CreditMemoUpdateInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected";
      currency?: string;
      customer_id?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      issued_at?: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        invoice_line_ref?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        reason_code?: string;
        return_quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      reason_code?: string;
      status?: "open" | "partially_applied" | "applied";
      total_amount?: string;
    };
    CustomerInput: {
      address?: Record<string, unknown>;
      billing_address?: Record<string, unknown>;
      category_ids?: Array<string>;
      company_name?: string;
      credit_limit?: string;
      currency?: string;
      description?: string;
      email?: string;
      metadata?: Record<string, unknown>;
      name: string;
      phone?: string;
      price_level_id?: string;
      sales_rep_id?: string;
      shipping_address?: Record<string, unknown>;
      tax_exempt?: boolean;
      tax_exempt_reason?: string;
      tax_exempt_status?: "none" | "exempt" | "pending" | "reverse_charge";
      tax_exemption_certificate?: Record<string, unknown>;
      tax_ids?: Array<Record<string, unknown>>;
    };
    CustomerRecord: {
      address?: Record<string, unknown>;
      balance?: string;
      billing_address?: Record<string, unknown>;
      category_ids?: Array<string>;
      company_name?: string;
      created_at?: string;
      credit_limit?: string;
      currency?: string;
      customer_id: string;
      description?: string;
      email?: string;
      metadata?: Record<string, unknown>;
      name: string;
      phone?: string;
      price_level_id?: string;
      sales_rep_id?: string;
      shipping_address?: Record<string, unknown>;
      tax_exempt?: boolean;
      tax_exempt_reason?: string;
      tax_exempt_status?: "none" | "exempt" | "pending" | "reverse_charge";
      tax_exemption_certificate?: Record<string, unknown>;
      tax_ids?: Array<Record<string, unknown>>;
      updated_at?: string;
    };
    CustomerUpdateInput: {
      address?: Record<string, unknown>;
      billing_address?: Record<string, unknown>;
      category_ids?: Array<string>;
      company_name?: string;
      credit_limit?: string;
      currency?: string;
      description?: string;
      email?: string;
      metadata?: Record<string, unknown>;
      name?: string;
      phone?: string;
      price_level_id?: string;
      sales_rep_id?: string;
      shipping_address?: Record<string, unknown>;
      tax_exempt?: boolean;
      tax_exempt_reason?: string;
      tax_exempt_status?: "none" | "exempt" | "pending" | "reverse_charge";
      tax_exemption_certificate?: Record<string, unknown>;
      tax_ids?: Array<Record<string, unknown>>;
    };
    DeletedEnvelope: {
      deleted: true;
      id: string;
      object: string;
      tombstoned?: true;
      voided?: true;
    };
    DepositInput: {
      cashback_account_id?: string;
      cashback_amount?: string;
      cashback_memo?: string;
      currency: string;
      deposit_date?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id: string;
      dimensions?: Record<string, unknown>;
      document_number?: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount: string;
        check_number?: string;
        currency?: string;
        customer_id?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        line_key: string;
        line_number?: number;
        line_ref?: string;
        metadata?: Record<string, unknown>;
        payment_method?: string;
        reference_number?: string;
        source_document_id?: string;
        source_document_number?: string;
        source_document_type: "payment" | "sales_receipt" | "other";
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      status?: "pending" | "deposited" | "void";
      total_amount: string;
    };
    DepositRecord: {
      cashback_account_id?: string;
      cashback_amount?: string;
      cashback_memo?: string;
      connection_id?: string;
      created_at?: string;
      currency: string;
      deposit_date?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id: string;
      dimensions?: Record<string, unknown>;
      document_number?: string;
      id?: string;
      line_items?: Array<{
        account_code?: string;
        account_id?: string;
        amount: string;
        check_number?: string;
        currency?: string;
        customer_id?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        line_key: string;
        line_number?: number;
        line_ref?: string;
        metadata?: Record<string, unknown>;
        payment_method?: string;
        reference_number?: string;
        source_document_id?: string;
        source_document_number?: string;
        source_document_type: "payment" | "sales_receipt" | "other";
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      source_id: string;
      source_system: string;
      status: "pending" | "deposited" | "void";
      total_amount: string;
      updated_at?: string;
    };
    DepositUpdateInput: {
      cashback_account_id?: string;
      cashback_amount?: string;
      cashback_memo?: string;
      currency?: string;
      deposit_date?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      document_number?: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount: string;
        check_number?: string;
        currency?: string;
        customer_id?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        line_key: string;
        line_number?: number;
        line_ref?: string;
        metadata?: Record<string, unknown>;
        payment_method?: string;
        reference_number?: string;
        source_document_id?: string;
        source_document_number?: string;
        source_document_type: "payment" | "sales_receipt" | "other";
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      status?: "pending" | "deposited" | "void";
      total_amount?: string;
    };
    ErrorResponse: {
      code: string;
      errors?: Array<{
        code?: string;
        field?: string;
        message?: string;
      }>;
      message: string;
      status: "error";
    };
    ExpenseInput: {
      amount: string;
      category?: string;
      currency: string;
      description?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      effective_date?: string;
      expense_account_code?: string;
      expense_account_id?: string;
      expense_date?: string;
      form_1099_type?: string;
      is_1099_eligible?: boolean;
      lines?: Array<{
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        expense_account_code?: string;
        expense_account_id?: string;
        line_key?: string;
        line_number?: number;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        quantity?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      payment_account_id?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      status?: string;
      tax_amount?: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    ExpenseRecord: {
      amount: string;
      category?: string;
      connection_id?: string;
      created_at?: string;
      currency: string;
      description?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      effective_date?: string;
      expense_account_code?: string;
      expense_account_id?: string;
      expense_date?: string;
      form_1099_type?: string;
      id?: string;
      is_1099_eligible?: boolean;
      line_items?: Array<{
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        expense_account_code?: string;
        expense_account_id?: string;
        line_key?: string;
        line_number?: number;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        quantity?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      payment_account_id?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      source_id: string;
      source_system: string;
      status: string;
      tax_amount?: string;
      updated_at?: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    ExpenseUpdateInput: {
      amount?: string;
      category?: string;
      currency?: string;
      description?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      effective_date?: string;
      expense_account_code?: string;
      expense_account_id?: string;
      expense_date?: string;
      form_1099_type?: string;
      is_1099_eligible?: boolean;
      lines?: Array<{
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        expense_account_code?: string;
        expense_account_id?: string;
        line_key?: string;
        line_number?: number;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        quantity?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      payment_account_id?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      status?: string;
      tax_amount?: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    InvoiceInput: {
      billing_address?: Record<string, unknown>;
      currency: string;
      customer_id?: string;
      customer_name?: string;
      discount_details?: Array<Record<string, unknown>>;
      document_number?: string;
      due_at?: string;
      issued_at?: string;
      lines: Array<{
        account_id?: string;
        amount: string;
        amount_includes_tax?: boolean;
        billing_period_end?: string;
        billing_period_start?: string;
        class_id?: string;
        currency?: string;
        description: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        fulfillment_line_ref?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        order_line_ref?: string;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        subscription_item_id?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      ship_method?: string;
      shipping_address?: Record<string, unknown>;
      shipping_details?: Record<string, unknown>;
      status?: string;
      tax_behavior?: "inclusive" | "exclusive";
      terms?: string;
      total_amount: string;
    };
    InvoiceRecord: {
      amount_paid?: string;
      balance_due?: string;
      billing_address?: Record<string, unknown>;
      connection_id?: string;
      created_at?: string;
      currency: string;
      customer?: {
        email?: string;
        id?: string;
        metadata?: Record<string, unknown>;
        name?: string;
      };
      discount_amount?: string;
      discount_details?: Array<Record<string, unknown>>;
      document_date?: string;
      document_number?: string;
      due_at?: string;
      effective_date?: string;
      id?: string;
      issued_at?: string;
      lines: Array<{
        account_id?: string;
        amount: string;
        amount_includes_tax?: boolean;
        billing_period_end?: string;
        billing_period_start?: string;
        class_id?: string;
        currency?: string;
        description: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        fulfillment_line_ref?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        order_line_ref?: string;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        subscription_item_id?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      payment_status?: "unpaid" | "partially_paid" | "paid" | "uncollectible";
      ship_method?: string;
      shipping_address?: Record<string, unknown>;
      shipping_details?: Record<string, unknown>;
      source_id: string;
      source_system: string;
      status?: string;
      subsidiary_id?: string;
      subtotal?: string;
      tax_amount?: string;
      tax_behavior?: "inclusive" | "exclusive";
      total_amount: string;
      updated_at?: string;
    };
    InvoiceUpdateInput: {
      billing_address?: Record<string, unknown>;
      currency?: string;
      customer_id?: string;
      customer_name?: string;
      discount_details?: Array<Record<string, unknown>>;
      document_number?: string;
      due_at?: string;
      issued_at?: string;
      lines?: Array<{
        account_id?: string;
        amount: string;
        amount_includes_tax?: boolean;
        billing_period_end?: string;
        billing_period_start?: string;
        class_id?: string;
        currency?: string;
        description: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        fulfillment_line_ref?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        order_line_ref?: string;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        subscription_item_id?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      ship_method?: string;
      shipping_address?: Record<string, unknown>;
      shipping_details?: Record<string, unknown>;
      status?: string;
      tax_behavior?: "inclusive" | "exclusive";
      terms?: string;
      total_amount?: string;
    };
    ItemInput: {
      active?: boolean;
      asset_account_id?: string;
      class_id?: string;
      cogs_account_id?: string;
      description?: string;
      expense_account_id?: string;
      is_purchased?: boolean;
      is_sold?: boolean;
      locations?: Array<{
        location_id?: string;
        quantity_on_hand?: string;
        reorder_point?: string;
      }>;
      metadata?: Record<string, unknown>;
      name: string;
      preferred_vendor_id?: string;
      purchase_cost?: string;
      quantity_on_hand?: string;
      reorder_point?: string;
      revenue_account_id?: string;
      sku?: string;
      subsidiary_id?: string;
      track_inventory?: boolean;
      type?: "good" | "service";
      unit_label?: string;
      unit_price?: string;
    };
    ItemRecord: {
      active?: boolean;
      asset_account_id?: string;
      class_id?: string;
      cogs_account_id?: string;
      connection_id?: string;
      created_at?: string;
      description?: string;
      expense_account_id?: string;
      is_purchased?: boolean;
      is_sold?: boolean;
      locations?: Array<{
        location_id?: string;
        quantity_on_hand?: string;
        reorder_point?: string;
      }>;
      metadata?: Record<string, unknown>;
      name: string;
      preferred_vendor_id?: string;
      product_id: string;
      purchase_cost?: string;
      quantity_on_hand?: string;
      reorder_point?: string;
      revenue_account_id?: string;
      sku?: string;
      source_system?: string;
      subsidiary_id?: string;
      track_inventory?: boolean;
      type?: "good" | "service";
      unit_label?: string;
      unit_price?: string;
      updated_at?: string;
    };
    ItemUpdateInput: {
      active?: boolean;
      asset_account_id?: string;
      class_id?: string;
      cogs_account_id?: string;
      description?: string;
      expense_account_id?: string;
      is_purchased?: boolean;
      is_sold?: boolean;
      locations?: Array<{
        location_id?: string;
        quantity_on_hand?: string;
        reorder_point?: string;
      }>;
      metadata?: Record<string, unknown>;
      name?: string;
      preferred_vendor_id?: string;
      purchase_cost?: string;
      quantity_on_hand?: string;
      reorder_point?: string;
      revenue_account_id?: string;
      sku?: string;
      subsidiary_id?: string;
      track_inventory?: boolean;
      type?: "good" | "service";
      unit_label?: string;
      unit_price?: string;
    };
    JournalEntryInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      currency?: string;
      currency_conversion_status?: "complete" | "not_required" | "missing_rate" | "legacy_unresolved";
      currency_schema_version?: number;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      effective_date?: string;
      entry_date: string;
      entry_number?: string;
      functional_currency?: string;
      lines: Array<{
        account_code?: string;
        account_id: string;
        class_id?: string;
        credit_amount?: string;
        debit_amount?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        exchange_rate?: string;
        exchange_rate_date?: string;
        exchange_rate_metadata?: Record<string, unknown>;
        exchange_rate_source?: string;
        functional_credit_amount?: string;
        functional_currency?: string;
        functional_debit_amount?: string;
        line_number?: number;
        line_ref?: string;
        location_id?: string;
        metadata?: Record<string, unknown>;
        transaction_credit_amount?: string;
        transaction_currency?: string;
        transaction_debit_amount?: string;
        valuation_basis?: "current" | "historical" | "closing" | "functional_residual";
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      posting_period?: string;
      primary_transaction_currency?: string;
      rate_date?: string;
      rate_provenance?: Record<string, unknown>;
      reverses_entry_id?: string;
      status: "draft" | "posted" | "pending_reversal" | "reversed" | "superseded" | "deleted";
    };
    JournalEntryRecord: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      connection_id?: string;
      created_at?: string;
      currency?: string;
      currency_conversion_status?: "complete" | "not_required" | "missing_rate" | "legacy_unresolved";
      currency_schema_version?: number;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      effective_date?: string;
      entry_date: string;
      entry_number?: string;
      functional_currency?: string;
      id?: string;
      lines: Array<{
        account_code?: string;
        account_id: string;
        class_id?: string;
        credit_amount?: string;
        debit_amount?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        exchange_rate?: string;
        exchange_rate_date?: string;
        exchange_rate_metadata?: Record<string, unknown>;
        exchange_rate_source?: string;
        functional_credit_amount?: string;
        functional_currency?: string;
        functional_debit_amount?: string;
        line_number?: number;
        line_ref?: string;
        location_id?: string;
        metadata?: Record<string, unknown>;
        transaction_credit_amount?: string;
        transaction_currency?: string;
        transaction_debit_amount?: string;
        valuation_basis?: "current" | "historical" | "closing" | "functional_residual";
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      posting_period?: string;
      primary_transaction_currency?: string;
      rate_date?: string;
      rate_provenance?: Record<string, unknown>;
      reverses_entry_id?: string;
      source_id: string;
      source_system: string;
      status: "draft" | "posted" | "pending_reversal" | "reversed" | "superseded" | "deleted";
      updated_at?: string;
    };
    JournalEntryUpdateInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      currency?: string;
      currency_conversion_status?: "complete" | "not_required" | "missing_rate" | "legacy_unresolved";
      currency_schema_version?: number;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      effective_date?: string;
      entry_date?: string;
      functional_currency?: string;
      lines?: Array<{
        account_code?: string;
        account_id: string;
        class_id?: string;
        credit_amount?: string;
        debit_amount?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        exchange_rate?: string;
        exchange_rate_date?: string;
        exchange_rate_metadata?: Record<string, unknown>;
        exchange_rate_source?: string;
        functional_credit_amount?: string;
        functional_currency?: string;
        functional_debit_amount?: string;
        line_number?: number;
        line_ref?: string;
        location_id?: string;
        metadata?: Record<string, unknown>;
        transaction_credit_amount?: string;
        transaction_currency?: string;
        transaction_debit_amount?: string;
        valuation_basis?: "current" | "historical" | "closing" | "functional_residual";
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      posting_period?: string;
      primary_transaction_currency?: string;
      rate_date?: string;
      rate_provenance?: Record<string, unknown>;
      reverses_entry_id?: string;
      status?: "draft" | "posted" | "pending_reversal" | "reversed" | "superseded" | "deleted";
    };
    ListEnvelope: {
      data: Array<ComponentSchemas["RecordEnvelope"]>;
      object: "list";
      pagination: ComponentSchemas["Pagination"];
    };
    Pagination: {
      has_more: boolean;
      limit: number;
      page: number;
      total_count: number;
    };
    PaymentInput: {
      allocations?: Array<{
        allocated_at?: string;
        allocation_id?: string;
        amount: string;
        document_amount?: string;
        document_currency?: string;
        final_allocation?: boolean;
        historical_rate?: string;
        historical_rate_date?: string;
        historical_rate_metadata?: Record<string, unknown>;
        historical_rate_source?: string;
        invoice_id: string;
        operational_adjustments?: Array<{
          account_id: string;
          exchange_rate: string;
          exchange_rate_date: string;
          exchange_rate_metadata?: Record<string, unknown>;
          exchange_rate_source: string;
          functional_amount: string;
          side: "debit" | "credit";
          transaction_amount: string;
          transaction_currency: string;
          type: "fee" | "discount" | "write_off" | "refund" | "overpayment";
        }>;
        original_document_amount?: string;
        original_functional_carrying_amount?: string;
        previously_applied_document_amount?: string;
        previously_relieved_functional_amount?: string;
        settlement_amount?: string;
        settlement_currency?: string;
      }>;
      amount: string;
      currency: string;
      customer_id?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      exchange_rate?: string;
      fees?: string;
      invoice_id?: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      net_amount?: string;
      occurred_at?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      reference_number?: string;
      settled_at?: string;
      status: "pending" | "completed" | "failed" | "refunded" | "void";
    };
    PaymentRecord: {
      allocations?: Array<{
        allocated_at?: string;
        allocation_id?: string;
        amount: string;
        document_amount?: string;
        document_currency?: string;
        final_allocation?: boolean;
        historical_rate?: string;
        historical_rate_date?: string;
        historical_rate_metadata?: Record<string, unknown>;
        historical_rate_source?: string;
        invoice_id: string;
        operational_adjustments?: Array<{
          account_id: string;
          exchange_rate: string;
          exchange_rate_date: string;
          exchange_rate_metadata?: Record<string, unknown>;
          exchange_rate_source: string;
          functional_amount: string;
          side: "debit" | "credit";
          transaction_amount: string;
          transaction_currency: string;
          type: "fee" | "discount" | "write_off" | "refund" | "overpayment";
        }>;
        original_document_amount?: string;
        original_functional_carrying_amount?: string;
        previously_applied_document_amount?: string;
        previously_relieved_functional_amount?: string;
        settlement_amount?: string;
        settlement_currency?: string;
      }>;
      amount: string;
      connection_id?: string;
      created_at?: string;
      currency: string;
      customer_id?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      exchange_rate?: string;
      fees?: string;
      invoice_id?: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      net_amount?: string;
      occurred_at?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      reference_number?: string;
      settled_at?: string;
      source_id: string;
      source_system: string;
      status: "pending" | "completed" | "failed" | "refunded" | "void";
      updated_at?: string;
    };
    PaymentUpdateInput: {
      allocations?: Array<{
        allocated_at?: string;
        allocation_id?: string;
        amount: string;
        document_amount?: string;
        document_currency?: string;
        final_allocation?: boolean;
        historical_rate?: string;
        historical_rate_date?: string;
        historical_rate_metadata?: Record<string, unknown>;
        historical_rate_source?: string;
        invoice_id: string;
        operational_adjustments?: Array<{
          account_id: string;
          exchange_rate: string;
          exchange_rate_date: string;
          exchange_rate_metadata?: Record<string, unknown>;
          exchange_rate_source: string;
          functional_amount: string;
          side: "debit" | "credit";
          transaction_amount: string;
          transaction_currency: string;
          type: "fee" | "discount" | "write_off" | "refund" | "overpayment";
        }>;
        original_document_amount?: string;
        original_functional_carrying_amount?: string;
        previously_applied_document_amount?: string;
        previously_relieved_functional_amount?: string;
        settlement_amount?: string;
        settlement_currency?: string;
      }>;
      amount?: string;
      currency?: string;
      customer_id?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      exchange_rate?: string;
      fees?: string;
      invoice_id?: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      net_amount?: string;
      occurred_at?: string;
      payment_method?: string;
      payment_method_details?: Record<string, unknown>;
      payment_method_type?: "check" | "credit_card" | "ach" | "cash" | "wire" | "other";
      reference_number?: string;
      settled_at?: string;
      status?: "pending" | "completed" | "failed" | "refunded" | "void";
    };
    PurchaseOrderInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      currency: string;
      description?: string;
      document_number?: string;
      expected_date?: string;
      issued_at: string;
      metadata?: Record<string, unknown>;
      total_amount: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    PurchaseOrderRecord: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      created_at?: string;
      currency: string;
      description?: string;
      document_number?: string;
      expected_date?: string;
      issued_at: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        billed_quantity?: string;
        class_id?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        line_key?: string;
        line_number?: number;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        quantity?: string;
        received_quantity?: string;
        tax_amount?: string;
        tax_code?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      po_id: string;
      source_system?: string;
      total_amount: string;
      updated_at?: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    PurchaseOrderUpdateInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      currency?: string;
      description?: string;
      document_number?: string;
      expected_date?: string;
      issued_at?: string;
      metadata?: Record<string, unknown>;
      total_amount?: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    QuoteInput: {
      currency: string;
      customer_id?: string;
      customer_name?: string;
      description?: string;
      document_number?: string;
      expires_at?: string;
      issued_at: string;
      metadata?: Record<string, unknown>;
      status?: "draft" | "open" | "accepted" | "expired" | "void";
      total_amount: string;
    };
    QuoteRecord: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      created_at?: string;
      currency: string;
      customer_id?: string;
      customer_name?: string;
      description?: string;
      document_number?: string;
      expires_at?: string;
      issued_at: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        class_id?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        line_key?: string;
        line_number?: number;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        quantity?: string;
        tax_amount?: string;
        tax_code?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      quote_id: string;
      source_system?: string;
      status?: "draft" | "open" | "accepted" | "expired" | "void";
      total_amount: string;
      updated_at?: string;
    };
    QuoteUpdateInput: {
      currency?: string;
      customer_id?: string;
      customer_name?: string;
      description?: string;
      document_number?: string;
      expires_at?: string;
      issued_at?: string;
      metadata?: Record<string, unknown>;
      status?: "draft" | "open" | "accepted" | "expired" | "void";
      total_amount?: string;
    };
    RecordEnvelope: {
      data: Record<string, unknown>;
      id: string;
      object: string;
    };
    RefundReceiptInput: {
      balance_transaction_id?: string;
      billing_address?: Record<string, unknown>;
      billing_country_code?: string;
      billing_state?: string;
      charge_id?: string;
      credit_memo_id?: string;
      currency: string;
      customer_id?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      discount_amount?: string;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      exchange_rate?: string;
      fee_amount?: string;
      fee_details?: Array<Record<string, unknown>>;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        charge_line_ref?: string;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: Record<string, unknown>;
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        payment_line_ref?: string;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<Record<string, unknown>>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: string;
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      net_amount?: string;
      original_payment_currency?: string;
      payment_id?: string;
      reason?: string;
      refund_date: string;
      refund_method?: string;
      settlement_currency?: string;
      shipping_address?: Record<string, unknown>;
      source_currency?: string;
      status?: "pending" | "succeeded" | "failed" | "canceled";
      subsidiary_id?: string;
      subtotal?: string;
      tax_amount?: string;
      total_amount: string;
    };
    RefundReceiptRecord: {
      balance_transaction_id?: string;
      billing_address?: Record<string, unknown>;
      billing_country_code?: string;
      billing_state?: string;
      charge_id?: string;
      created_at?: string;
      credit_memo_id?: string;
      currency: string;
      customer_id?: string;
      customer_name?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      discount_amount?: string;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      exchange_rate?: string;
      fee_amount?: string;
      fee_details?: Array<Record<string, unknown>>;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        charge_line_ref?: string;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: Record<string, unknown>;
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        payment_line_ref?: string;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<Record<string, unknown>>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: string;
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      net_amount?: string;
      original_payment_currency?: string;
      payment_id?: string;
      reason?: string;
      refund_date: string;
      refund_id: string;
      refund_method?: string;
      settlement_currency?: string;
      shipping_address?: Record<string, unknown>;
      source_currency?: string;
      source_metadata?: Record<string, unknown>;
      source_system?: string;
      status?: "pending" | "succeeded" | "failed" | "canceled";
      subsidiary_id?: string;
      subtotal?: string;
      tax_amount?: string;
      total_amount: string;
      updated_at?: string;
    };
    RefundReceiptUpdateInput: {
      balance_transaction_id?: string;
      billing_address?: Record<string, unknown>;
      billing_country_code?: string;
      billing_state?: string;
      charge_id?: string;
      credit_memo_id?: string;
      currency?: string;
      customer_id?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      discount_amount?: string;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      exchange_rate?: string;
      fee_amount?: string;
      fee_details?: Array<Record<string, unknown>>;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        charge_line_ref?: string;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: Record<string, unknown>;
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        payment_line_ref?: string;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<Record<string, unknown>>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: string;
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      memo?: string;
      metadata?: Record<string, unknown>;
      net_amount?: string;
      original_payment_currency?: string;
      payment_id?: string;
      reason?: string;
      refund_date?: string;
      refund_method?: string;
      settlement_currency?: string;
      shipping_address?: Record<string, unknown>;
      source_currency?: string;
      status?: "pending" | "succeeded" | "failed" | "canceled";
      subsidiary_id?: string;
      subtotal?: string;
      tax_amount?: string;
      total_amount?: string;
    };
    SalesOrderInput: {
      currency: string;
      customer_id?: string;
      document_number?: string;
      issued_at?: string;
      metadata?: Record<string, unknown>;
      status?: "draft" | "open" | "closed" | "void";
      total_amount: string;
    };
    SalesOrderRecord: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      created_at?: string;
      currency: string;
      customer_id?: string;
      customer_name?: string;
      document_number?: string;
      issued_at?: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        class_id?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        fulfilled_quantity?: string;
        invoiced_quantity?: string;
        line_key?: string;
        line_number?: number;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        quantity?: string;
        tax_amount?: string;
        tax_code?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      sales_order_id: string;
      source_system?: string;
      status?: "draft" | "open" | "closed" | "void";
      total_amount: string;
      updated_at?: string;
    };
    SalesOrderUpdateInput: {
      currency?: string;
      customer_id?: string;
      document_number?: string;
      issued_at?: string;
      metadata?: Record<string, unknown>;
      status?: "draft" | "open" | "closed" | "void";
      total_amount?: string;
    };
    SalesReceiptInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      currency: string;
      customer_id?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      line_items?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      location_id?: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      payment_method?: string;
      receipt_date?: string;
      register_id?: string;
      revenue_account_id?: string;
      sales_rep_id?: string;
      ship_method?: string;
      status?: string;
      total_amount: string;
    };
    SalesReceiptRecord: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      connection_id?: string;
      created_at?: string;
      currency: string;
      customer_id?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      discount_amount?: string;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      id?: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      location_id?: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      payment_method?: string;
      receipt_date?: string;
      register_id?: string;
      revenue_account_id?: string;
      sales_rep_id?: string;
      ship_method?: string;
      source_id: string;
      source_system: string;
      status: string;
      subtotal?: string;
      tax_amount?: string;
      total_amount: string;
      updated_at?: string;
    };
    SalesReceiptUpdateInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      currency?: string;
      customer_id?: string;
      deposit_to_account_code?: string;
      deposit_to_account_id?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      line_items?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        class_id?: string;
        currency?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      location_id?: string;
      memo?: string;
      metadata?: Record<string, unknown>;
      payment_method?: string;
      receipt_date?: string;
      register_id?: string;
      revenue_account_id?: string;
      sales_rep_id?: string;
      ship_method?: string;
      status?: string;
      total_amount?: string;
    };
    VendorBillInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      bill_date?: string;
      currency: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      document_number?: string;
      due_date?: string;
      effective_date?: string;
      form_1099_type?: string;
      is_1099_eligible?: boolean;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        billable?: boolean;
        class_id?: string;
        currency?: string;
        customer_id?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      purchase_order_id?: string;
      status: "draft" | "pending_approval" | "approved" | "rejected" | "void" | "open" | "paid" | "unpaid" | "partially_paid" | "overdue";
      total_amount: string;
      vendor_id: string;
    };
    VendorBillRecord: {
      amount_paid?: string;
      amount_remaining?: string;
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      bill_date?: string;
      connection_id?: string;
      created_at?: string;
      currency: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      document_number?: string;
      due_date?: string;
      effective_date?: string;
      form_1099_type?: string;
      id?: string;
      is_1099_eligible?: boolean;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        billable?: boolean;
        class_id?: string;
        currency?: string;
        customer_id?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      paid_date?: string;
      payment_status?: "unpaid" | "partially_paid" | "paid" | "uncollectible";
      proof?: "invoice" | "receipt";
      purchase_order_id?: string;
      source_id: string;
      source_system: string;
      status: "draft" | "pending_approval" | "approved" | "rejected" | "void" | "open" | "paid" | "unpaid" | "partially_paid" | "overdue";
      total_amount: string;
      updated_at?: string;
      vat_allocation?: "taxed" | "exempt" | "shared";
      vat_mention?: "none" | "reverse_charge" | "not_applicable_293b" | "exempt";
      vat_to_check?: boolean;
      vendor_id: string;
      vendor_name?: string;
    };
    VendorBillUpdateInput: {
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      bill_date?: string;
      currency?: string;
      dimensions?: Record<string, unknown>;
      document_date?: string;
      document_number?: string;
      due_date?: string;
      effective_date?: string;
      form_1099_type?: string;
      is_1099_eligible?: boolean;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        amount_includes_tax?: boolean;
        billable?: boolean;
        class_id?: string;
        currency?: string;
        customer_id?: string;
        description?: string;
        detail?: {
          account_id?: string;
          basis_amount?: string;
          class_id?: string;
          discount_amount?: string;
          discount_percent?: string;
          item_id?: string;
          location_id?: string;
          metadata?: Record<string, unknown>;
          product?: Record<string, unknown>;
          quantity?: string;
          sku?: string;
          subtotal_amount?: string;
          type: "item" | "discount" | "subtotal" | "description_only";
          unit_amount?: string;
        };
        dimensions?: Record<string, unknown>;
        discount_amount?: string;
        line_key?: string;
        line_number?: number;
        line_ref?: string;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        product?: Record<string, unknown>;
        product_id?: string;
        quantity?: string;
        sku?: string;
        tax_amount?: string;
        tax_code?: string;
        tax_details?: Array<{
          allocation_ref?: string;
          amount_includes_tax: boolean;
          fulfillment_ref?: string;
          jurisdiction_code?: string;
          jurisdiction_level?: string;
          jurisdiction_name?: string;
          metadata?: Record<string, unknown>;
          provider_detail_ref?: string;
          provider_key?: string;
          provider_tax_rate_ref?: string;
          rate?: string;
          ship_from_ref?: string;
          ship_to_ref?: string;
          tax_amount: string;
          tax_code?: string;
          tax_detail_ref: string;
          tax_name?: string;
          tax_type?: string;
          taxability_reason?: string;
          taxable_amount?: string;
        }>;
        tax_exempt_reason?: string;
        tax_rate?: string;
        tax_status?: "taxable" | "exempt" | "zero_rated" | "reverse_charge" | "not_applicable";
        taxable_amount?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      purchase_order_id?: string;
      status?: "draft" | "pending_approval" | "approved" | "rejected" | "void" | "open" | "paid" | "unpaid" | "partially_paid" | "overdue";
      total_amount?: string;
      vendor_id?: string;
    };
    VendorCreditInput: {
      credit_date: string;
      currency: string;
      description?: string;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      metadata?: Record<string, unknown>;
      total_amount: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    VendorCreditRecord: {
      amount_remaining?: string;
      application_status?: "open" | "partially_applied" | "applied";
      approval_status?: "draft" | "pending_approval" | "approved" | "rejected" | "void";
      created_at?: string;
      credit_date: string;
      credit_id: string;
      currency: string;
      description?: string;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      lines?: Array<{
        account_code?: string;
        account_id?: string;
        amount?: string;
        bill_line_ref?: string;
        class_id?: string;
        description?: string;
        dimensions?: Record<string, unknown>;
        line_key?: string;
        line_number?: number;
        line_type?: "product" | "service" | "discount" | "tax" | "shipping" | "subtotal" | "description_only";
        location_id?: string;
        metadata?: Record<string, unknown>;
        quantity?: string;
        reason_code?: string;
        tax_amount?: string;
        tax_code?: string;
        unit_amount?: string;
      }>;
      metadata?: Record<string, unknown>;
      source_system?: string;
      total_amount: string;
      updated_at?: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    VendorCreditUpdateInput: {
      credit_date?: string;
      currency?: string;
      description?: string;
      document_date?: string;
      document_number?: string;
      effective_date?: string;
      metadata?: Record<string, unknown>;
      total_amount?: string;
      vendor_id?: string;
      vendor_name?: string;
    };
    VendorInput: {
      accounts_payable_account_id?: string;
      address?: Record<string, unknown>;
      category_ids?: Array<string>;
      company_name?: string;
      currency?: string;
      default_expense_account_id?: string;
      email?: string;
      metadata?: Record<string, unknown>;
      name: string;
      phone?: string;
      tax_ids?: Array<Record<string, unknown>>;
    };
    VendorRecord: {
      accounts_payable_account_id?: string;
      address?: Record<string, unknown>;
      category_ids?: Array<string>;
      company_name?: string;
      created_at?: string;
      currency?: string;
      default_expense_account_id?: string;
      email?: string;
      metadata?: Record<string, unknown>;
      name: string;
      phone?: string;
      tax_ids?: Array<Record<string, unknown>>;
      updated_at?: string;
      vendor_id: string;
    };
    VendorUpdateInput: {
      accounts_payable_account_id?: string;
      address?: Record<string, unknown>;
      category_ids?: Array<string>;
      company_name?: string;
      currency?: string;
      default_expense_account_id?: string;
      email?: string;
      metadata?: Record<string, unknown>;
      name?: string;
      phone?: string;
      tax_ids?: Array<Record<string, unknown>>;
    };
  };
}

export type ComponentSchemas = Components["schemas"];

export interface OperationMap {
  approveCreditMemo: {
    method: "POST";
    path: "/v1/credit_memos/{id}/approve";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CreditMemoRecord"];
      object?: "credit_memo";
    });
  };

  approveDocument: {
    method: "POST";
    path: "/v1/documents/{id}/approve";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: {
      external_reference: string;
      id: string;
      merged?: boolean;
      object: "document";
      proof?: "invoice" | "receipt" | null | null;
      record_id?: string | null;
      record_type?: string | null;
      status: "processing" | "failed" | "awaiting_review" | "approved" | "dismissed";
    };
  };

  approveExpense: {
    method: "POST";
    path: "/v1/expenses/{id}/approve";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ExpenseRecord"];
      object?: "expense";
    });
  };

  approveInvoice: {
    method: "POST";
    path: "/v1/invoices/{id}/approve";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  approveSalesReceipt: {
    method: "POST";
    path: "/v1/sales_receipts/{id}/approve";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesReceiptRecord"];
      object?: "sales_receipt";
    });
  };

  approveVendorBill: {
    method: "POST";
    path: "/v1/vendor_bills/{id}/approve";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorBillRecord"];
      object?: "vendor_bill";
    });
  };

  batchCategorizeBankTransactions: {
    method: "POST";
    path: "/v1/bank/transactions/batch";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: {
      transactions?: Array<{
        action?: "categorize" | "exclude";
        exclude_reason?: string;
        expense_account_id?: string;
        id?: string;
        revenue_account_id?: string;
        transaction_type?: string;
        transfer_account_id?: string;
      }>;
    };
    response: {
      data: {
        failed: number;
        processed: number;
        results: Array<{
          id?: string | null;
          reason?: string | null;
          status: "success" | "error";
        }>;
        succeeded: number;
      };
      object: "batch_result";
    };
  };

  bulkCreateAccounts: {
    method: "POST";
    path: "/v1/accounts/bulk";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: {
      accounts: Array<{
        account_id?: string;
        active?: boolean;
        code?: string;
        description?: string;
        name: string;
        parent_name?: string;
        slot?: string;
        sub_type?: string;
        subsidiary_id?: string;
        type: "asset" | "liability" | "equity" | "revenue" | "expense";
      }>;
    };
    response: {
      data: {
        failed: number;
        processed: number;
        results: Array<{
          account?: Record<string, unknown>;
          index: number;
          reason?: Record<string, unknown>;
          status: "success" | "error";
        }>;
        succeeded: number;
      };
      object: "bulk_result";
    };
  };

  categorizeBankTransaction: {
    method: "POST";
    path: "/v1/bank/transactions/{id}/categorize";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankTransactionRecord"];
      object?: "bank_transaction";
    });
  };

  confirmInvoice: {
    method: "POST";
    path: "/v1/invoices/{id}/confirm";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  confirmJournalEntry: {
    method: "POST";
    path: "/v1/journal_entries/{id}/confirm";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["JournalEntryRecord"];
      object?: "journal_entry";
    });
  };

  confirmPayment: {
    method: "POST";
    path: "/v1/payments/{id}/confirm";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["PaymentRecord"];
      object?: "payment";
    });
  };

  createAccount: {
    method: "POST";
    path: "/v1/accounts";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["AccountInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["AccountRecord"];
      object?: "account";
    });
  };

  createAttachment: {
    method: "POST";
    path: "/v1/attachments";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: {
      base64_content: string;
      content_type: string;
      description?: string;
      filename: string;
      kind?: string;
      record_id: string;
      record_type: string;
      source?: string;
      title?: string;
    };
    response: {
      data: {
        base64_content?: string | null;
        byte_size?: number;
        content_type?: string;
        description?: string | null;
        filename?: string;
        id?: string;
        kind?: string | null;
        source?: string | null;
        title?: string | null;
      };
      id: string;
      object: "attachment";
    };
  };

  createBankTransfer: {
    method: "POST";
    path: "/v1/bank_transfers";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["BankTransferInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankTransferRecord"];
      object?: "bank_transfer";
    });
  };

  createBillPayment: {
    method: "POST";
    path: "/v1/bill_payments";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["BillPaymentInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BillPaymentRecord"];
      object?: "bill_payment";
    });
  };

  createCreditMemo: {
    method: "POST";
    path: "/v1/credit_memos";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["CreditMemoInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CreditMemoRecord"];
      object?: "credit_memo";
    });
  };

  createCustomer: {
    method: "POST";
    path: "/v1/customers";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["CustomerInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CustomerRecord"];
      object?: "customer";
    });
  };

  createDeposit: {
    method: "POST";
    path: "/v1/deposits";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["DepositInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["DepositRecord"];
      object?: "deposit";
    });
  };

  createDocument: {
    method: "POST";
    path: "/v1/documents";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: {
      base64_content: string;
      content_type: "application/pdf" | "image/jpeg" | "image/png" | "image/webp";
      document_type_hint?: "invoice" | "receipt" | "quote";
      external_reference: string;
      filename: string;
      source?: Record<string, unknown>;
    };
    response: {
      external_reference: string;
      id: string;
      object: "document";
      status: "processing" | "failed" | "awaiting_review" | "approved" | "dismissed";
    };
  };

  createExpense: {
    method: "POST";
    path: "/v1/expenses";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["ExpenseInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ExpenseRecord"];
      object?: "expense";
    });
  };

  createInvoice: {
    method: "POST";
    path: "/v1/invoices";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["InvoiceInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  createItem: {
    method: "POST";
    path: "/v1/items";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["ItemInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ItemRecord"];
      object?: "item";
    });
  };

  createJournalEntry: {
    method: "POST";
    path: "/v1/journal_entries";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["JournalEntryInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["JournalEntryRecord"];
      object?: "journal_entry";
    });
  };

  createPayment: {
    method: "POST";
    path: "/v1/payments";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["PaymentInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["PaymentRecord"];
      object?: "payment";
    });
  };

  createPurchaseOrder: {
    method: "POST";
    path: "/v1/purchase_orders";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["PurchaseOrderInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["PurchaseOrderRecord"];
      object?: "purchase_order";
    });
  };

  createQuote: {
    method: "POST";
    path: "/v1/quotes";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["QuoteInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["QuoteRecord"];
      object?: "quote";
    });
  };

  createRecurringTemplate: {
    method: "POST";
    path: "/v1/recurring_templates";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: {
      day_of_month?: number;
      day_of_week?: string;
      document_payload: Record<string, unknown>;
      end_date?: string;
      end_type?: "never" | "on_date" | "after_count";
      entity_type: "invoice" | "vendor_bill";
      frequency?: "daily" | "weekly" | "monthly" | "yearly";
      max_occurrences?: number;
      mode?: "scheduled" | "reminder";
      month?: string;
      name: string;
      schedule?: string;
      start_date?: string;
      time_of_day?: string;
    };
    response: {
      data: {
        active?: boolean;
        created_at?: string | null;
        end_date?: string | null;
        end_type?: "never" | "on_date" | "after_count";
        entity_type?: "invoice" | "vendor_bill";
        id?: string;
        last_run_at?: string | null;
        max_occurrences?: number | null;
        mode?: "scheduled" | "reminder";
        name?: string;
        next_run_at?: string | null;
        occurrence_count?: number;
        payload?: Record<string, unknown>;
        schedule?: string;
        schedule_label?: string;
        start_date?: string | null;
        updated_at?: string | null;
      };
      id: string;
      object: "recurring_template";
    };
  };

  createRefundReceipt: {
    method: "POST";
    path: "/v1/refund_receipts";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["RefundReceiptInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["RefundReceiptRecord"];
      object?: "refund_receipt";
    });
  };

  createSalesOrder: {
    method: "POST";
    path: "/v1/sales_orders";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["SalesOrderInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesOrderRecord"];
      object?: "sales_order";
    });
  };

  createSalesReceipt: {
    method: "POST";
    path: "/v1/sales_receipts";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["SalesReceiptInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesReceiptRecord"];
      object?: "sales_receipt";
    });
  };

  createVendor: {
    method: "POST";
    path: "/v1/vendors";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["VendorInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorRecord"];
      object?: "vendor";
    });
  };

  createVendorBill: {
    method: "POST";
    path: "/v1/vendor_bills";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["VendorBillInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorBillRecord"];
      object?: "vendor_bill";
    });
  };

  createVendorCredit: {
    method: "POST";
    path: "/v1/vendor_credits";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: ComponentSchemas["VendorCreditInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorCreditRecord"];
      object?: "vendor_credit";
    });
  };

  createWebhookEndpoint: {
    method: "POST";
    path: "/v1/webhook_endpoints";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: {
      description?: string | null;
      event_types: Array<string>;
      url: string;
    };
    response: {
      data: {
        created_at?: string;
        description?: string | null;
        event_types?: Array<string>;
        last_failure_at?: string | null;
        last_success_at?: string | null;
        secret?: string;
        secret_prefix?: string;
        status?: string;
        updated_at?: string;
        url?: string;
      };
      id: string;
      object: "webhook_endpoint";
    };
  };

  deleteAttachment: {
    method: "DELETE";
    path: "/v1/attachments/{id}";
    pathParams: {
      id: string;
    };
    query: {
      record_type?: string;
      record_id?: string;
    };
    body: never;
    response: {
      deleted: boolean;
      id: string;
      object: "attachment";
    };
  };

  deleteBankTransfer: {
    method: "DELETE";
    path: "/v1/bank_transfers/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteBillPayment: {
    method: "DELETE";
    path: "/v1/bill_payments/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteCreditMemo: {
    method: "DELETE";
    path: "/v1/credit_memos/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteCustomer: {
    method: "DELETE";
    path: "/v1/customers/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteDeposit: {
    method: "DELETE";
    path: "/v1/deposits/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteExpense: {
    method: "DELETE";
    path: "/v1/expenses/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteInvoice: {
    method: "DELETE";
    path: "/v1/invoices/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteItem: {
    method: "DELETE";
    path: "/v1/items/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteJournalEntry: {
    method: "DELETE";
    path: "/v1/journal_entries/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deletePurchaseOrder: {
    method: "DELETE";
    path: "/v1/purchase_orders/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteQuote: {
    method: "DELETE";
    path: "/v1/quotes/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteRefundReceipt: {
    method: "DELETE";
    path: "/v1/refund_receipts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteSalesOrder: {
    method: "DELETE";
    path: "/v1/sales_orders/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteSalesReceipt: {
    method: "DELETE";
    path: "/v1/sales_receipts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteVendor: {
    method: "DELETE";
    path: "/v1/vendors/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteVendorBill: {
    method: "DELETE";
    path: "/v1/vendor_bills/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteVendorCredit: {
    method: "DELETE";
    path: "/v1/vendor_credits/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["DeletedEnvelope"];
  };

  deleteWebhookEndpoint: {
    method: "DELETE";
    path: "/v1/webhook_endpoints/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: {
      deleted: boolean;
      id: string;
      object: "webhook_endpoint";
    };
  };

  downloadAttachment: {
    method: "GET";
    path: "/v1/attachments/{id}/download";
    pathParams: {
      id: string;
    };
    query: {
      record_type?: string;
      record_id?: string;
    };
    body: never;
    response: unknown;
  };

  exportBalanceSheet: {
    method: "POST";
    path: "/v1/reports/balance_sheet/export";
    pathParams: Record<string, never>;
    query: {
      as_of_date?: string;
    };
    body: never;
    response: {
      download_url: string;
      format?: string;
      id: string;
      object: "export";
      report_type?: string;
    };
  };

  exportBalanceSheetPdf: {
    method: "POST";
    path: "/v1/reports/balance_sheet/export_pdf";
    pathParams: Record<string, never>;
    query: {
      as_of_date?: string;
    };
    body: never;
    response: {
      download_url: string;
      format?: string;
      id: string;
      object: "export";
      report_type?: string;
    };
  };

  exportCashFlow: {
    method: "POST";
    path: "/v1/reports/cash_flow/export";
    pathParams: Record<string, never>;
    query: {
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: {
      download_url: string;
      format?: string;
      id: string;
      object: "export";
      report_type?: string;
    };
  };

  exportCashFlowPdf: {
    method: "POST";
    path: "/v1/reports/cash_flow/export_pdf";
    pathParams: Record<string, never>;
    query: {
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: {
      download_url: string;
      format?: string;
      id: string;
      object: "export";
      report_type?: string;
    };
  };

  exportDataset: {
    method: "POST";
    path: "/v1/datasets/{id}/export";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: {
      data: {
        dataset_id: string;
        dataset_name: string;
        download_url: string;
        row_count: number;
      };
      id: string;
      object: "export";
    };
  };

  exportIncomeStatement: {
    method: "POST";
    path: "/v1/reports/income_statement/export";
    pathParams: Record<string, never>;
    query: {
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: {
      download_url: string;
      format?: string;
      id: string;
      object: "export";
      report_type?: string;
    };
  };

  exportIncomeStatementPdf: {
    method: "POST";
    path: "/v1/reports/income_statement/export_pdf";
    pathParams: Record<string, never>;
    query: {
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: {
      download_url: string;
      format?: string;
      id: string;
      object: "export";
      report_type?: string;
    };
  };

  exportTrialBalance: {
    method: "POST";
    path: "/v1/reports/trial_balance/export";
    pathParams: Record<string, never>;
    query: {
      as_of_date?: string;
    };
    body: never;
    response: {
      download_url: string;
      format?: string;
      id: string;
      object: "export";
      report_type?: string;
    };
  };

  getAccount: {
    method: "GET";
    path: "/v1/accounts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: {
      data: {
        account_type: "asset" | "liability" | "equity" | "revenue" | "expense";
        balance?: string | null;
        code?: string | null;
        description?: string | null;
        is_active: boolean;
        name: string;
        normal_balance: "debit" | "credit";
      };
      id: string;
      object: "account";
    };
  };

  getAttachment: {
    method: "GET";
    path: "/v1/attachments/{id}";
    pathParams: {
      id: string;
    };
    query: {
      record_type?: string;
      record_id?: string;
      include_content?: boolean;
    };
    body: never;
    response: {
      data: {
        base64_content?: string | null;
        byte_size?: number;
        content_type?: string;
        description?: string | null;
        filename?: string;
        id?: string;
        kind?: string | null;
        source?: string | null;
        title?: string | null;
      };
      id: string;
      object: "attachment";
    };
  };

  getBalanceSheet: {
    method: "GET";
    path: "/v1/reports/balance_sheet";
    pathParams: Record<string, never>;
    query: {
      as_of_date?: string;
    };
    body: never;
    response: {
      accounting_method?: string;
      as_of_date?: string;
      assets?: {
        name?: string;
        rows?: Array<Record<string, unknown>>;
        total?: string;
      };
      balanced?: boolean;
      equity?: {
        name?: string;
        rows?: Array<Record<string, unknown>>;
        total?: string;
      };
      liabilities?: {
        name?: string;
        rows?: Array<Record<string, unknown>>;
        total?: string;
      };
      object: "report";
      report_type: "balance_sheet";
      tenant_id: string;
      total_assets?: string;
      total_equity?: string;
      total_liabilities?: string;
    };
  };

  getBankAccount: {
    method: "GET";
    path: "/v1/bank/accounts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankAccountRecord"];
      object?: "bank_account";
    });
  };

  getBankTransaction: {
    method: "GET";
    path: "/v1/bank/transactions/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankTransactionRecord"];
      object?: "bank_transaction";
    });
  };

  getBankTransfer: {
    method: "GET";
    path: "/v1/bank_transfers/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankTransferRecord"];
      object?: "bank_transfer";
    });
  };

  getBillPayment: {
    method: "GET";
    path: "/v1/bill_payments/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BillPaymentRecord"];
      object?: "bill_payment";
    });
  };

  getCashFlow: {
    method: "GET";
    path: "/v1/reports/cash_flow";
    pathParams: Record<string, never>;
    query: {
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: {
      accounting_method?: string;
      actual_change_in_cash?: string;
      beginning_cash?: string;
      end_date?: string;
      ending_cash?: string;
      financing?: {
        rows?: Array<{
          account_code?: string | null;
          account_id?: string;
          account_name?: string | null;
          account_sub_type?: string | null;
          account_type?: string | null;
          amount?: string;
          closing_balance?: string;
          delta?: string;
          opening_balance?: string;
          section?: string;
        }>;
        total?: string;
      };
      investing?: {
        rows?: Array<{
          account_code?: string | null;
          account_id?: string;
          account_name?: string | null;
          account_sub_type?: string | null;
          account_type?: string | null;
          amount?: string;
          closing_balance?: string;
          delta?: string;
          opening_balance?: string;
          section?: string;
        }>;
        total?: string;
      };
      net_change_in_cash?: string;
      net_income?: string;
      object: "report";
      operating?: {
        adjustments?: Array<{
          account_code?: string | null;
          account_id?: string;
          account_name?: string | null;
          account_sub_type?: string | null;
          account_type?: string | null;
          amount?: string;
          closing_balance?: string;
          delta?: string;
          opening_balance?: string;
          section?: string;
        }>;
        total?: string;
        working_capital?: Array<{
          account_code?: string | null;
          account_id?: string;
          account_name?: string | null;
          account_sub_type?: string | null;
          account_type?: string | null;
          amount?: string;
          closing_balance?: string;
          delta?: string;
          opening_balance?: string;
          section?: string;
        }>;
      };
      reconciled?: boolean;
      reconciliation_difference?: string;
      report_type: "cash_flow";
      start_date?: string;
      tenant_id: string;
    };
  };

  getCompany: {
    method: "GET";
    path: "/v1/company";
    pathParams: Record<string, never>;
    query: Record<string, never>;
    body: never;
    response: {
      id: string;
      name: string;
      object: "company";
    };
  };

  getCreditMemo: {
    method: "GET";
    path: "/v1/credit_memos/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CreditMemoRecord"];
      object?: "credit_memo";
    });
  };

  getCustomer: {
    method: "GET";
    path: "/v1/customers/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CustomerRecord"];
      object?: "customer";
    });
  };

  getDataset: {
    method: "GET";
    path: "/v1/datasets/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: {
      data: {
        columns?: Array<string>;
        description?: string | null;
        filters?: Record<string, unknown>;
        is_default?: boolean;
        json_schema?: Record<string, unknown>;
        name?: string;
        schema_version?: number;
        scope?: string;
        sort?: Array<Record<string, unknown>>;
        temporal_params?: Record<string, unknown>;
      };
      id: string;
      object: "dataset";
    };
  };

  getDeposit: {
    method: "GET";
    path: "/v1/deposits/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["DepositRecord"];
      object?: "deposit";
    });
  };

  getDocument: {
    method: "GET";
    path: "/v1/documents/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: {
      external_reference: string;
      id: string;
      object: "document";
      proof?: "invoice" | "receipt" | null | null;
      record_id?: string | null;
      record_type?: string | null;
      status: "processing" | "failed" | "awaiting_review" | "approved" | "dismissed";
    };
  };

  getDocumentContent: {
    method: "GET";
    path: "/v1/documents/{id}/content";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: unknown;
  };

  getExpense: {
    method: "GET";
    path: "/v1/expenses/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ExpenseRecord"];
      object?: "expense";
    });
  };

  getIncomeStatement: {
    method: "GET";
    path: "/v1/reports/income_statement";
    pathParams: Record<string, never>;
    query: {
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: {
      accounting_method?: string;
      cogs?: {
        name?: string;
        rows?: Array<Record<string, unknown>>;
        total?: string;
      };
      end_date?: string;
      expenses?: {
        name?: string;
        rows?: Array<Record<string, unknown>>;
        total?: string;
      };
      gross_profit?: string;
      income?: {
        name?: string;
        rows?: Array<Record<string, unknown>>;
        total?: string;
      };
      net_income?: string;
      object: "report";
      report_type: "income_statement";
      start_date?: string;
      tenant_id: string;
    };
  };

  getInvoice: {
    method: "GET";
    path: "/v1/invoices/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  getItem: {
    method: "GET";
    path: "/v1/items/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ItemRecord"];
      object?: "item";
    });
  };

  getJournalEntry: {
    method: "GET";
    path: "/v1/journal_entries/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["JournalEntryRecord"];
      object?: "journal_entry";
    });
  };

  getPayment: {
    method: "GET";
    path: "/v1/payments/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["PaymentRecord"];
      object?: "payment";
    });
  };

  getPurchaseOrder: {
    method: "GET";
    path: "/v1/purchase_orders/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["PurchaseOrderRecord"];
      object?: "purchase_order";
    });
  };

  getQuote: {
    method: "GET";
    path: "/v1/quotes/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["QuoteRecord"];
      object?: "quote";
    });
  };

  getRefundReceipt: {
    method: "GET";
    path: "/v1/refund_receipts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["RefundReceiptRecord"];
      object?: "refund_receipt";
    });
  };

  getSalesOrder: {
    method: "GET";
    path: "/v1/sales_orders/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesOrderRecord"];
      object?: "sales_order";
    });
  };

  getSalesReceipt: {
    method: "GET";
    path: "/v1/sales_receipts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesReceiptRecord"];
      object?: "sales_receipt";
    });
  };

  getTrialBalance: {
    method: "GET";
    path: "/v1/reports/trial_balance";
    pathParams: Record<string, never>;
    query: {
      as_of_date?: string;
    };
    body: never;
    response: {
      as_of_date: string;
      balanced?: boolean;
      object: "report";
      report_type: "trial_balance";
      rows: Array<{
        account_code?: string | null;
        account_id: string;
        account_name: string;
        account_type: string;
        credit_total: string;
        debit_total: string;
        net_credit: string;
        net_debit: string;
      }>;
      tenant_id: string;
      totals: {
        balanced?: boolean;
        credits?: string;
        debits?: string;
      };
    };
  };

  getVatEstimate: {
    method: "GET";
    path: "/v1/reports/vat_estimate";
    pathParams: Record<string, never>;
    query: {
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: {
      basis: "document_date";
      collected: string;
      currency: string;
      deductible: string;
      documents: number;
      drafts: number;
      end_date: string;
      estimate: string;
      not_covered: {
        deduction_unset: number;
        other_currency: number;
        reverse_charge: number;
        unknown_vat: number;
      };
      object: "vat_estimate";
      start_date: string;
    };
  };

  getVendor: {
    method: "GET";
    path: "/v1/vendors/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorRecord"];
      object?: "vendor";
    });
  };

  getVendorBill: {
    method: "GET";
    path: "/v1/vendor_bills/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorBillRecord"];
      object?: "vendor_bill";
    });
  };

  getVendorCredit: {
    method: "GET";
    path: "/v1/vendor_credits/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorCreditRecord"];
      object?: "vendor_credit";
    });
  };

  listAccount: {
    method: "GET";
    path: "/v1/accounts";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      as_of_date?: string;
      type?: string;
      active?: boolean;
    };
    body: never;
    response: {
      as_of_date: string;
      data: Array<{
        data: {
          account_type: "asset" | "liability" | "equity" | "revenue" | "expense";
          balance?: string | null;
          code?: string | null;
          is_active: boolean;
          name: string;
          normal_balance: "debit" | "credit";
        };
        id: string;
        object: "account";
      }>;
      object: "list";
      pagination: {
        limit: number;
        page: number;
      };
    };
  };

  listAttachments: {
    method: "GET";
    path: "/v1/attachments";
    pathParams: Record<string, never>;
    query: {
      record_type?: string;
      record_id?: string;
    };
    body: never;
    response: {
      count?: number;
      data: Array<{
        base64_content?: string | null;
        byte_size?: number;
        content_type?: string;
        description?: string | null;
        filename?: string;
        id?: string;
        kind?: string | null;
        source?: string | null;
        title?: string | null;
      }>;
      object: "list";
      pagination: {
        has_more: boolean;
        limit: number;
        page: number;
        total_count: number;
      };
    };
  };

  listBankAccount: {
    method: "GET";
    path: "/v1/bank/accounts";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["BankAccountRecord"];
        object?: "bank_account";
      })>;
    });
  };

  listBankTransaction: {
    method: "GET";
    path: "/v1/bank/transactions";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      bank_account_id?: string;
      status?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["BankTransactionRecord"];
        object?: "bank_transaction";
      })>;
    });
  };

  listBankTransactionMatches: {
    method: "GET";
    path: "/v1/bank/transactions/{id}/matches";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: {
      data: Array<{
        amount?: string | null;
        amount_difference?: string | null;
        confidence: number;
        counterparty_id?: string | null;
        counterparty_name?: string | null;
        date?: string | null;
        days_apart?: number;
        document_id: string;
        document_type: "invoice" | "vendor_bill" | "expense";
        match_key: string;
        match_reasons: Array<string>;
        object: "bank_transaction_match";
      }>;
      object: "list";
      pagination: {
        has_more: boolean;
        limit: number;
        page: number;
        total_count: number;
      };
    };
  };

  listBankTransfer: {
    method: "GET";
    path: "/v1/bank_transfers";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      start_date?: string;
      end_date?: string;
      from_account_id?: string;
      to_account_id?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["BankTransferRecord"];
        object?: "bank_transfer";
      })>;
    });
  };

  listBillPayment: {
    method: "GET";
    path: "/v1/bill_payments";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["BillPaymentRecord"];
        object?: "bill_payment";
      })>;
    });
  };

  listCreditMemo: {
    method: "GET";
    path: "/v1/credit_memos";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      approval_status?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["CreditMemoRecord"];
        object?: "credit_memo";
      })>;
    });
  };

  listCustomer: {
    method: "GET";
    path: "/v1/customers";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      name?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["CustomerRecord"];
        object?: "customer";
      })>;
    });
  };

  listDatasets: {
    method: "GET";
    path: "/v1/datasets";
    pathParams: Record<string, never>;
    query: {
      scope?: string;
    };
    body: never;
    response: {
      data: Array<{
        data: {
          columns?: Array<string>;
          description?: string | null;
          filters?: Record<string, unknown>;
          is_default?: boolean;
          json_schema?: Record<string, unknown>;
          name?: string;
          schema_version?: number;
          scope?: string;
          sort?: Array<Record<string, unknown>>;
          temporal_params?: Record<string, unknown>;
        };
        id: string;
        object: "dataset";
      }>;
      object: "list";
    };
  };

  listDeposit: {
    method: "GET";
    path: "/v1/deposits";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["DepositRecord"];
        object?: "deposit";
      })>;
    });
  };

  listDocuments: {
    method: "GET";
    path: "/v1/documents";
    pathParams: Record<string, never>;
    query: {
      external_reference?: string;
      source?: string;
      since?: string;
      imported_since?: string;
    };
    body: never;
    response: {
      external_reference: string;
      id: string;
      object: "document";
      proof?: "invoice" | "receipt" | null | null;
      record_id?: string | null;
      record_type?: string | null;
      status: "processing" | "failed" | "awaiting_review" | "approved" | "dismissed";
    };
  };

  listExpense: {
    method: "GET";
    path: "/v1/expenses";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["ExpenseRecord"];
        object?: "expense";
      })>;
    });
  };

  listInvoice: {
    method: "GET";
    path: "/v1/invoices";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      customer_id?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["InvoiceRecord"];
        object?: "invoice";
      })>;
    });
  };

  listItem: {
    method: "GET";
    path: "/v1/items";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      name?: string;
      type?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["ItemRecord"];
        object?: "item";
      })>;
    });
  };

  listJournalEntry: {
    method: "GET";
    path: "/v1/journal_entries";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["JournalEntryRecord"];
        object?: "journal_entry";
      })>;
    });
  };

  listPayment: {
    method: "GET";
    path: "/v1/payments";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      invoice_id?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["PaymentRecord"];
        object?: "payment";
      })>;
    });
  };

  listPendingBankTransactions: {
    method: "GET";
    path: "/v1/bank/transactions/pending";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
    };
    body: never;
    response: {
      data: Array<{
        data: Record<string, unknown>;
        id: string;
        object: "bank_transaction";
      }>;
      object: "list";
      pagination: {
        has_more: boolean;
        limit: number;
        page: number;
        total_count: number;
      };
      total_pending?: number;
    };
  };

  listPurchaseOrder: {
    method: "GET";
    path: "/v1/purchase_orders";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      approval_status?: string;
      vendor_id?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["PurchaseOrderRecord"];
        object?: "purchase_order";
      })>;
    });
  };

  listQuote: {
    method: "GET";
    path: "/v1/quotes";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      approval_status?: string;
      customer_id?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["QuoteRecord"];
        object?: "quote";
      })>;
    });
  };

  listRecurringTemplates: {
    method: "GET";
    path: "/v1/recurring_templates";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      entity_type?: string;
      active?: boolean;
    };
    body: never;
    response: {
      data: Array<{
        data: {
          active?: boolean;
          created_at?: string | null;
          end_date?: string | null;
          end_type?: "never" | "on_date" | "after_count";
          entity_type?: "invoice" | "vendor_bill";
          id?: string;
          last_run_at?: string | null;
          max_occurrences?: number | null;
          mode?: "scheduled" | "reminder";
          name?: string;
          next_run_at?: string | null;
          occurrence_count?: number;
          payload?: Record<string, unknown>;
          schedule?: string;
          schedule_label?: string;
          start_date?: string | null;
          updated_at?: string | null;
        };
        id: string;
        object: "recurring_template";
      }>;
      object: "list";
      pagination: {
        has_more: boolean;
        limit: number;
        page: number;
        total_count: number;
      };
    };
  };

  listRefundReceipt: {
    method: "GET";
    path: "/v1/refund_receipts";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      customer_id?: string;
      payment_id?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["RefundReceiptRecord"];
        object?: "refund_receipt";
      })>;
    });
  };

  listSalesOrder: {
    method: "GET";
    path: "/v1/sales_orders";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      customer_id?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["SalesOrderRecord"];
        object?: "sales_order";
      })>;
    });
  };

  listSalesReceipt: {
    method: "GET";
    path: "/v1/sales_receipts";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["SalesReceiptRecord"];
        object?: "sales_receipt";
      })>;
    });
  };

  listVendor: {
    method: "GET";
    path: "/v1/vendors";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      name?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["VendorRecord"];
        object?: "vendor";
      })>;
    });
  };

  listVendorBill: {
    method: "GET";
    path: "/v1/vendor_bills";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      proof?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["VendorBillRecord"];
        object?: "vendor_bill";
      })>;
    });
  };

  listVendorCredit: {
    method: "GET";
    path: "/v1/vendor_credits";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
      status?: string;
      approval_status?: string;
      application_status?: string;
      vendor_id?: string;
      start_date?: string;
      end_date?: string;
    };
    body: never;
    response: ComponentSchemas["ListEnvelope"] & ({
      data?: Array<ComponentSchemas["RecordEnvelope"] & ({
        data?: ComponentSchemas["VendorCreditRecord"];
        object?: "vendor_credit";
      })>;
    });
  };

  listWebhookEndpoints: {
    method: "GET";
    path: "/v1/webhook_endpoints";
    pathParams: Record<string, never>;
    query: {
      limit?: number;
      page?: number;
      sort?: string;
    };
    body: never;
    response: {
      data: Array<{
        data: {
          created_at?: string;
          description?: string | null;
          event_types?: Array<string>;
          last_failure_at?: string | null;
          last_success_at?: string | null;
          secret_prefix?: string;
          status?: string;
          updated_at?: string;
          url?: string;
        };
        id: string;
        object: "webhook_endpoint";
      }>;
      object: "list";
      pagination: {
        has_more: boolean;
        limit: number;
        page: number;
        total_count: number;
      };
    };
  };

  mark_paidInvoice: {
    method: "POST";
    path: "/v1/invoices/{id}/mark_paid";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  queryDatasetData: {
    method: "GET";
    path: "/v1/datasets/{id}/data";
    pathParams: {
      id: string;
    };
    query: {
      format?: string;
      limit?: number;
      offset?: number;
    };
    body: never;
    response: {
      data: Array<Record<string, unknown>>;
      meta: {
        has_more: boolean;
        limit: number;
        offset: number;
        total_count: number;
      };
      object: "dataset_query";
      pagination: {
        has_more: boolean;
        limit: number;
        offset: number;
        total_count: number;
      };
    };
  };

  reconcileBankTransaction: {
    method: "POST";
    path: "/v1/bank/transactions/{id}/reconcile";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankTransactionRecord"];
      object?: "bank_transaction";
    });
  };

  rejectCreditMemo: {
    method: "POST";
    path: "/v1/credit_memos/{id}/reject";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CreditMemoRecord"];
      object?: "credit_memo";
    });
  };

  rejectExpense: {
    method: "POST";
    path: "/v1/expenses/{id}/reject";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ExpenseRecord"];
      object?: "expense";
    });
  };

  rejectInvoice: {
    method: "POST";
    path: "/v1/invoices/{id}/reject";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  rejectSalesReceipt: {
    method: "POST";
    path: "/v1/sales_receipts/{id}/reject";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesReceiptRecord"];
      object?: "sales_receipt";
    });
  };

  rejectVendorBill: {
    method: "POST";
    path: "/v1/vendor_bills/{id}/reject";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorBillRecord"];
      object?: "vendor_bill";
    });
  };

  submitCreditMemo: {
    method: "POST";
    path: "/v1/credit_memos/{id}/submit";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CreditMemoRecord"];
      object?: "credit_memo";
    });
  };

  submitExpense: {
    method: "POST";
    path: "/v1/expenses/{id}/submit";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ExpenseRecord"];
      object?: "expense";
    });
  };

  submitInvoice: {
    method: "POST";
    path: "/v1/invoices/{id}/submit";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  submitSalesReceipt: {
    method: "POST";
    path: "/v1/sales_receipts/{id}/submit";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesReceiptRecord"];
      object?: "sales_receipt";
    });
  };

  submitVendorBill: {
    method: "POST";
    path: "/v1/vendor_bills/{id}/submit";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorBillRecord"];
      object?: "vendor_bill";
    });
  };

  syncBankAccount: {
    method: "POST";
    path: "/v1/bank/accounts/{id}/sync";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankAccountRecord"];
      object?: "bank_account";
    });
  };

  unreconcileBankTransaction: {
    method: "POST";
    path: "/v1/bank/transactions/{id}/unreconcile";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankTransactionRecord"];
      object?: "bank_transaction";
    });
  };

  updateAccount: {
    method: "PUT";
    path: "/v1/accounts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["AccountUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["AccountRecord"];
      object?: "account";
    });
  };

  updateBankTransfer: {
    method: "PUT";
    path: "/v1/bank_transfers/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["BankTransferUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BankTransferRecord"];
      object?: "bank_transfer";
    });
  };

  updateBillPayment: {
    method: "PUT";
    path: "/v1/bill_payments/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["BillPaymentUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["BillPaymentRecord"];
      object?: "bill_payment";
    });
  };

  updateCreditMemo: {
    method: "PUT";
    path: "/v1/credit_memos/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["CreditMemoUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CreditMemoRecord"];
      object?: "credit_memo";
    });
  };

  updateCustomer: {
    method: "PUT";
    path: "/v1/customers/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["CustomerUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CustomerRecord"];
      object?: "customer";
    });
  };

  updateDeposit: {
    method: "PUT";
    path: "/v1/deposits/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["DepositUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["DepositRecord"];
      object?: "deposit";
    });
  };

  updateExpense: {
    method: "PUT";
    path: "/v1/expenses/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["ExpenseUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ExpenseRecord"];
      object?: "expense";
    });
  };

  updateInvoice: {
    method: "PUT";
    path: "/v1/invoices/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["InvoiceUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  updateItem: {
    method: "PUT";
    path: "/v1/items/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["ItemUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ItemRecord"];
      object?: "item";
    });
  };

  updateJournalEntry: {
    method: "PUT";
    path: "/v1/journal_entries/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["JournalEntryUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["JournalEntryRecord"];
      object?: "journal_entry";
    });
  };

  updateJournalEntryMemo: {
    method: "PATCH";
    path: "/v1/journal_entries/{id}/memo";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: {
      memo: string;
    };
    response: {
      data: {
        entry_date?: string;
        entry_number?: string | null;
        lines?: Array<{
          account_code?: string | null;
          account_id: string;
          account_name?: string | null;
          class_id?: string | null;
          credit_amount?: string | null;
          debit_amount?: string | null;
          dimensions?: Record<string, unknown>;
          id: string;
          line_number: number;
          location_id?: string | null;
          memo?: string | null;
        }>;
        memo?: string | null;
        posted_at?: string | null;
        status?: string;
        totals?: {
          balanced?: boolean;
          credits?: string;
          debits?: string;
        };
      };
      id: string;
      object: "journal_entry";
    };
  };

  updatePurchaseOrder: {
    method: "PUT";
    path: "/v1/purchase_orders/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["PurchaseOrderUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["PurchaseOrderRecord"];
      object?: "purchase_order";
    });
  };

  updateQuote: {
    method: "PUT";
    path: "/v1/quotes/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["QuoteUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["QuoteRecord"];
      object?: "quote";
    });
  };

  updateRefundReceipt: {
    method: "PUT";
    path: "/v1/refund_receipts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["RefundReceiptUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["RefundReceiptRecord"];
      object?: "refund_receipt";
    });
  };

  updateSalesOrder: {
    method: "PUT";
    path: "/v1/sales_orders/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["SalesOrderUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesOrderRecord"];
      object?: "sales_order";
    });
  };

  updateSalesReceipt: {
    method: "PUT";
    path: "/v1/sales_receipts/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["SalesReceiptUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesReceiptRecord"];
      object?: "sales_receipt";
    });
  };

  updateVendor: {
    method: "PUT";
    path: "/v1/vendors/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["VendorUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorRecord"];
      object?: "vendor";
    });
  };

  updateVendorBill: {
    method: "PUT";
    path: "/v1/vendor_bills/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["VendorBillUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorBillRecord"];
      object?: "vendor_bill";
    });
  };

  updateVendorCredit: {
    method: "PUT";
    path: "/v1/vendor_credits/{id}";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: ComponentSchemas["VendorCreditUpdateInput"];
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorCreditRecord"];
      object?: "vendor_credit";
    });
  };

  voidCreditMemo: {
    method: "POST";
    path: "/v1/credit_memos/{id}/void";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["CreditMemoRecord"];
      object?: "credit_memo";
    });
  };

  voidExpense: {
    method: "POST";
    path: "/v1/expenses/{id}/void";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["ExpenseRecord"];
      object?: "expense";
    });
  };

  voidInvoice: {
    method: "POST";
    path: "/v1/invoices/{id}/void";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["InvoiceRecord"];
      object?: "invoice";
    });
  };

  voidSalesReceipt: {
    method: "POST";
    path: "/v1/sales_receipts/{id}/void";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["SalesReceiptRecord"];
      object?: "sales_receipt";
    });
  };

  voidVendorBill: {
    method: "POST";
    path: "/v1/vendor_bills/{id}/void";
    pathParams: {
      id: string;
    };
    query: Record<string, never>;
    body: never;
    response: ComponentSchemas["RecordEnvelope"] & ({
      data?: ComponentSchemas["VendorBillRecord"];
      object?: "vendor_bill";
    });
  };

}

export type OperationId = keyof OperationMap;
export type OperationPathParams<K extends OperationId> = OperationMap[K]["pathParams"];
export type OperationQuery<K extends OperationId> = OperationMap[K]["query"];
export type OperationBody<K extends OperationId> = OperationMap[K]["body"];
export type OperationResponse<K extends OperationId> = OperationMap[K]["response"];

export const operations = {
  approveCreditMemo: { method: "POST", path: "/v1/credit_memos/{id}/approve" },
  approveDocument: { method: "POST", path: "/v1/documents/{id}/approve" },
  approveExpense: { method: "POST", path: "/v1/expenses/{id}/approve" },
  approveInvoice: { method: "POST", path: "/v1/invoices/{id}/approve" },
  approveSalesReceipt: { method: "POST", path: "/v1/sales_receipts/{id}/approve" },
  approveVendorBill: { method: "POST", path: "/v1/vendor_bills/{id}/approve" },
  batchCategorizeBankTransactions: { method: "POST", path: "/v1/bank/transactions/batch" },
  bulkCreateAccounts: { method: "POST", path: "/v1/accounts/bulk" },
  categorizeBankTransaction: { method: "POST", path: "/v1/bank/transactions/{id}/categorize" },
  confirmInvoice: { method: "POST", path: "/v1/invoices/{id}/confirm" },
  confirmJournalEntry: { method: "POST", path: "/v1/journal_entries/{id}/confirm" },
  confirmPayment: { method: "POST", path: "/v1/payments/{id}/confirm" },
  createAccount: { method: "POST", path: "/v1/accounts" },
  createAttachment: { method: "POST", path: "/v1/attachments" },
  createBankTransfer: { method: "POST", path: "/v1/bank_transfers" },
  createBillPayment: { method: "POST", path: "/v1/bill_payments" },
  createCreditMemo: { method: "POST", path: "/v1/credit_memos" },
  createCustomer: { method: "POST", path: "/v1/customers" },
  createDeposit: { method: "POST", path: "/v1/deposits" },
  createDocument: { method: "POST", path: "/v1/documents" },
  createExpense: { method: "POST", path: "/v1/expenses" },
  createInvoice: { method: "POST", path: "/v1/invoices" },
  createItem: { method: "POST", path: "/v1/items" },
  createJournalEntry: { method: "POST", path: "/v1/journal_entries" },
  createPayment: { method: "POST", path: "/v1/payments" },
  createPurchaseOrder: { method: "POST", path: "/v1/purchase_orders" },
  createQuote: { method: "POST", path: "/v1/quotes" },
  createRecurringTemplate: { method: "POST", path: "/v1/recurring_templates" },
  createRefundReceipt: { method: "POST", path: "/v1/refund_receipts" },
  createSalesOrder: { method: "POST", path: "/v1/sales_orders" },
  createSalesReceipt: { method: "POST", path: "/v1/sales_receipts" },
  createVendor: { method: "POST", path: "/v1/vendors" },
  createVendorBill: { method: "POST", path: "/v1/vendor_bills" },
  createVendorCredit: { method: "POST", path: "/v1/vendor_credits" },
  createWebhookEndpoint: { method: "POST", path: "/v1/webhook_endpoints" },
  deleteAttachment: { method: "DELETE", path: "/v1/attachments/{id}" },
  deleteBankTransfer: { method: "DELETE", path: "/v1/bank_transfers/{id}" },
  deleteBillPayment: { method: "DELETE", path: "/v1/bill_payments/{id}" },
  deleteCreditMemo: { method: "DELETE", path: "/v1/credit_memos/{id}" },
  deleteCustomer: { method: "DELETE", path: "/v1/customers/{id}" },
  deleteDeposit: { method: "DELETE", path: "/v1/deposits/{id}" },
  deleteExpense: { method: "DELETE", path: "/v1/expenses/{id}" },
  deleteInvoice: { method: "DELETE", path: "/v1/invoices/{id}" },
  deleteItem: { method: "DELETE", path: "/v1/items/{id}" },
  deleteJournalEntry: { method: "DELETE", path: "/v1/journal_entries/{id}" },
  deletePurchaseOrder: { method: "DELETE", path: "/v1/purchase_orders/{id}" },
  deleteQuote: { method: "DELETE", path: "/v1/quotes/{id}" },
  deleteRefundReceipt: { method: "DELETE", path: "/v1/refund_receipts/{id}" },
  deleteSalesOrder: { method: "DELETE", path: "/v1/sales_orders/{id}" },
  deleteSalesReceipt: { method: "DELETE", path: "/v1/sales_receipts/{id}" },
  deleteVendor: { method: "DELETE", path: "/v1/vendors/{id}" },
  deleteVendorBill: { method: "DELETE", path: "/v1/vendor_bills/{id}" },
  deleteVendorCredit: { method: "DELETE", path: "/v1/vendor_credits/{id}" },
  deleteWebhookEndpoint: { method: "DELETE", path: "/v1/webhook_endpoints/{id}" },
  downloadAttachment: { method: "GET", path: "/v1/attachments/{id}/download" },
  exportBalanceSheet: { method: "POST", path: "/v1/reports/balance_sheet/export" },
  exportBalanceSheetPdf: { method: "POST", path: "/v1/reports/balance_sheet/export_pdf" },
  exportCashFlow: { method: "POST", path: "/v1/reports/cash_flow/export" },
  exportCashFlowPdf: { method: "POST", path: "/v1/reports/cash_flow/export_pdf" },
  exportDataset: { method: "POST", path: "/v1/datasets/{id}/export" },
  exportIncomeStatement: { method: "POST", path: "/v1/reports/income_statement/export" },
  exportIncomeStatementPdf: { method: "POST", path: "/v1/reports/income_statement/export_pdf" },
  exportTrialBalance: { method: "POST", path: "/v1/reports/trial_balance/export" },
  getAccount: { method: "GET", path: "/v1/accounts/{id}" },
  getAttachment: { method: "GET", path: "/v1/attachments/{id}" },
  getBalanceSheet: { method: "GET", path: "/v1/reports/balance_sheet" },
  getBankAccount: { method: "GET", path: "/v1/bank/accounts/{id}" },
  getBankTransaction: { method: "GET", path: "/v1/bank/transactions/{id}" },
  getBankTransfer: { method: "GET", path: "/v1/bank_transfers/{id}" },
  getBillPayment: { method: "GET", path: "/v1/bill_payments/{id}" },
  getCashFlow: { method: "GET", path: "/v1/reports/cash_flow" },
  getCompany: { method: "GET", path: "/v1/company" },
  getCreditMemo: { method: "GET", path: "/v1/credit_memos/{id}" },
  getCustomer: { method: "GET", path: "/v1/customers/{id}" },
  getDataset: { method: "GET", path: "/v1/datasets/{id}" },
  getDeposit: { method: "GET", path: "/v1/deposits/{id}" },
  getDocument: { method: "GET", path: "/v1/documents/{id}" },
  getDocumentContent: { method: "GET", path: "/v1/documents/{id}/content" },
  getExpense: { method: "GET", path: "/v1/expenses/{id}" },
  getIncomeStatement: { method: "GET", path: "/v1/reports/income_statement" },
  getInvoice: { method: "GET", path: "/v1/invoices/{id}" },
  getItem: { method: "GET", path: "/v1/items/{id}" },
  getJournalEntry: { method: "GET", path: "/v1/journal_entries/{id}" },
  getPayment: { method: "GET", path: "/v1/payments/{id}" },
  getPurchaseOrder: { method: "GET", path: "/v1/purchase_orders/{id}" },
  getQuote: { method: "GET", path: "/v1/quotes/{id}" },
  getRefundReceipt: { method: "GET", path: "/v1/refund_receipts/{id}" },
  getSalesOrder: { method: "GET", path: "/v1/sales_orders/{id}" },
  getSalesReceipt: { method: "GET", path: "/v1/sales_receipts/{id}" },
  getTrialBalance: { method: "GET", path: "/v1/reports/trial_balance" },
  getVatEstimate: { method: "GET", path: "/v1/reports/vat_estimate" },
  getVendor: { method: "GET", path: "/v1/vendors/{id}" },
  getVendorBill: { method: "GET", path: "/v1/vendor_bills/{id}" },
  getVendorCredit: { method: "GET", path: "/v1/vendor_credits/{id}" },
  listAccount: { method: "GET", path: "/v1/accounts" },
  listAttachments: { method: "GET", path: "/v1/attachments" },
  listBankAccount: { method: "GET", path: "/v1/bank/accounts" },
  listBankTransaction: { method: "GET", path: "/v1/bank/transactions" },
  listBankTransactionMatches: { method: "GET", path: "/v1/bank/transactions/{id}/matches" },
  listBankTransfer: { method: "GET", path: "/v1/bank_transfers" },
  listBillPayment: { method: "GET", path: "/v1/bill_payments" },
  listCreditMemo: { method: "GET", path: "/v1/credit_memos" },
  listCustomer: { method: "GET", path: "/v1/customers" },
  listDatasets: { method: "GET", path: "/v1/datasets" },
  listDeposit: { method: "GET", path: "/v1/deposits" },
  listDocuments: { method: "GET", path: "/v1/documents" },
  listExpense: { method: "GET", path: "/v1/expenses" },
  listInvoice: { method: "GET", path: "/v1/invoices" },
  listItem: { method: "GET", path: "/v1/items" },
  listJournalEntry: { method: "GET", path: "/v1/journal_entries" },
  listPayment: { method: "GET", path: "/v1/payments" },
  listPendingBankTransactions: { method: "GET", path: "/v1/bank/transactions/pending" },
  listPurchaseOrder: { method: "GET", path: "/v1/purchase_orders" },
  listQuote: { method: "GET", path: "/v1/quotes" },
  listRecurringTemplates: { method: "GET", path: "/v1/recurring_templates" },
  listRefundReceipt: { method: "GET", path: "/v1/refund_receipts" },
  listSalesOrder: { method: "GET", path: "/v1/sales_orders" },
  listSalesReceipt: { method: "GET", path: "/v1/sales_receipts" },
  listVendor: { method: "GET", path: "/v1/vendors" },
  listVendorBill: { method: "GET", path: "/v1/vendor_bills" },
  listVendorCredit: { method: "GET", path: "/v1/vendor_credits" },
  listWebhookEndpoints: { method: "GET", path: "/v1/webhook_endpoints" },
  mark_paidInvoice: { method: "POST", path: "/v1/invoices/{id}/mark_paid" },
  queryDatasetData: { method: "GET", path: "/v1/datasets/{id}/data" },
  reconcileBankTransaction: { method: "POST", path: "/v1/bank/transactions/{id}/reconcile" },
  rejectCreditMemo: { method: "POST", path: "/v1/credit_memos/{id}/reject" },
  rejectExpense: { method: "POST", path: "/v1/expenses/{id}/reject" },
  rejectInvoice: { method: "POST", path: "/v1/invoices/{id}/reject" },
  rejectSalesReceipt: { method: "POST", path: "/v1/sales_receipts/{id}/reject" },
  rejectVendorBill: { method: "POST", path: "/v1/vendor_bills/{id}/reject" },
  submitCreditMemo: { method: "POST", path: "/v1/credit_memos/{id}/submit" },
  submitExpense: { method: "POST", path: "/v1/expenses/{id}/submit" },
  submitInvoice: { method: "POST", path: "/v1/invoices/{id}/submit" },
  submitSalesReceipt: { method: "POST", path: "/v1/sales_receipts/{id}/submit" },
  submitVendorBill: { method: "POST", path: "/v1/vendor_bills/{id}/submit" },
  syncBankAccount: { method: "POST", path: "/v1/bank/accounts/{id}/sync" },
  unreconcileBankTransaction: { method: "POST", path: "/v1/bank/transactions/{id}/unreconcile" },
  updateAccount: { method: "PUT", path: "/v1/accounts/{id}" },
  updateBankTransfer: { method: "PUT", path: "/v1/bank_transfers/{id}" },
  updateBillPayment: { method: "PUT", path: "/v1/bill_payments/{id}" },
  updateCreditMemo: { method: "PUT", path: "/v1/credit_memos/{id}" },
  updateCustomer: { method: "PUT", path: "/v1/customers/{id}" },
  updateDeposit: { method: "PUT", path: "/v1/deposits/{id}" },
  updateExpense: { method: "PUT", path: "/v1/expenses/{id}" },
  updateInvoice: { method: "PUT", path: "/v1/invoices/{id}" },
  updateItem: { method: "PUT", path: "/v1/items/{id}" },
  updateJournalEntry: { method: "PUT", path: "/v1/journal_entries/{id}" },
  updateJournalEntryMemo: { method: "PATCH", path: "/v1/journal_entries/{id}/memo" },
  updatePurchaseOrder: { method: "PUT", path: "/v1/purchase_orders/{id}" },
  updateQuote: { method: "PUT", path: "/v1/quotes/{id}" },
  updateRefundReceipt: { method: "PUT", path: "/v1/refund_receipts/{id}" },
  updateSalesOrder: { method: "PUT", path: "/v1/sales_orders/{id}" },
  updateSalesReceipt: { method: "PUT", path: "/v1/sales_receipts/{id}" },
  updateVendor: { method: "PUT", path: "/v1/vendors/{id}" },
  updateVendorBill: { method: "PUT", path: "/v1/vendor_bills/{id}" },
  updateVendorCredit: { method: "PUT", path: "/v1/vendor_credits/{id}" },
  voidCreditMemo: { method: "POST", path: "/v1/credit_memos/{id}/void" },
  voidExpense: { method: "POST", path: "/v1/expenses/{id}/void" },
  voidInvoice: { method: "POST", path: "/v1/invoices/{id}/void" },
  voidSalesReceipt: { method: "POST", path: "/v1/sales_receipts/{id}/void" },
  voidVendorBill: { method: "POST", path: "/v1/vendor_bills/{id}/void" },
} as const satisfies {
  [K in OperationId]: {
    method: OperationMap[K]["method"];
    path: OperationMap[K]["path"];
  };
};
