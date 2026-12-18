# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.OpenAPI.RouteRegistry do
  @moduledoc """
  Declarative mapping of data contracts to API route prefixes and supported operations.

  Each entry defines which contract backs a route group, what CRUD operations are available,
  any custom actions, and route-specific query parameters. The OpenAPI spec generator
  iterates this registry to produce paths and schemas.
  """

  alias Backfill.Contracts.Canonical.BankTransfer, as: CanonicalBankTransferContract
  alias Backfill.Contracts.Canonical.BillPayment, as: CanonicalBillPaymentContract
  alias Backfill.Contracts.Canonical.CreditMemo, as: CanonicalCreditMemoContract
  alias Backfill.Contracts.Canonical.Deposit, as: CanonicalDepositContract
  alias Backfill.Contracts.Canonical.Expense, as: CanonicalExpenseContract
  alias Backfill.Contracts.Canonical.Invoice, as: CanonicalInvoiceContract
  alias Backfill.Contracts.Canonical.JournalEntry, as: CanonicalJournalEntryContract
  alias Backfill.Contracts.Canonical.Payment, as: CanonicalPaymentContract
  alias Backfill.Contracts.Canonical.SalesReceipt, as: CanonicalSalesReceiptContract
  alias Backfill.Contracts.Canonical.VendorBill, as: CanonicalVendorBillContract
  alias Backfill.Contracts.Projection
  alias Backfill.Contracts.Surface, as: SurfaceContracts
  alias Backfill.Contracts.Surface.BankTransferProjections
  alias Backfill.Contracts.Surface.BillPaymentProjections
  alias Backfill.Contracts.Surface.CreditMemoProjections
  alias Backfill.Contracts.Surface.DepositProjections
  alias Backfill.Contracts.Surface.ExpenseProjections
  alias Backfill.Contracts.Surface.InvoiceProjections
  alias Backfill.Contracts.Surface.Item, as: ItemContract
  alias Backfill.Contracts.Surface.ItemProjections
  alias Backfill.Contracts.Surface.PaymentProjections
  alias Backfill.Contracts.Surface.PurchaseOrder, as: PurchaseOrderContract
  alias Backfill.Contracts.Surface.PurchaseOrderProjections
  alias Backfill.Contracts.Surface.Quote, as: QuoteContract
  alias Backfill.Contracts.Surface.QuoteProjections
  alias Backfill.Contracts.Surface.RefundReceipt, as: RefundReceiptContract
  alias Backfill.Contracts.Surface.RefundReceiptProjections
  alias Backfill.Contracts.Surface.SalesOrder, as: SalesOrderContract
  alias Backfill.Contracts.Surface.SalesOrderProjections
  alias Backfill.Contracts.Surface.SalesReceiptProjections
  alias Backfill.Contracts.Surface.VendorBillProjections
  alias Backfill.Contracts.Surface.VendorCredit, as: VendorCreditContract
  alias Backfill.Contracts.Surface.VendorCreditProjections

  @type operation :: :index | :show | :create | :update | :delete

  @type custom_action :: %{
          action: String.t(),
          method: :post | :get,
          description: String.t(),
          required_scopes: [String.t()] | nil,
          scope_mode: String.t() | nil,
          deprecated: boolean()
        }

  @type query_param :: %{
          name: String.t(),
          type: String.t(),
          description: String.t()
        }

  @type entry :: %{
          contract: module() | nil,
          path_prefix: String.t(),
          tag: String.t(),
          operations: [operation()],
          custom_actions: [custom_action()],
          query_params: [query_param()],
          id_param: String.t(),
          input_schema: map() | nil,
          update_input_schema: map() | nil,
          record_schema: map() | nil,
          index_response_schema: map() | nil,
          show_response_schema: map() | nil,
          schema_name: String.t() | nil,
          object_name: String.t() | nil,
          command_idempotency?: boolean(),
          lifecycle_command_idempotency?: boolean(),
          delete_description: String.t() | nil,
          read_scopes: [String.t()],
          write_scopes: [String.t()]
        }

  @full_crud_ops [:index, :show, :create, :update, :delete]
  @read_create_ops [:index, :show, :create]
  @read_only_ops [:index, :show]
  @entry_defaults %{
    custom_actions: [],
    query_params: [],
    id_param: "id",
    input_schema: nil,
    update_input_schema: nil,
    record_schema: nil,
    index_response_schema: nil,
    show_response_schema: nil,
    schema_name: nil,
    object_name: nil,
    command_idempotency?: false,
    lifecycle_command_idempotency?: false,
    delete_description: nil,
    read_scopes: ["finance:read"],
    write_scopes: ["finance:write"]
  }

  @doc "Returns all route registry entries for contract-backed API resources."
  @spec entries() :: [entry()]
  def entries do
    [
      # ── Full CRUD ──────────────────────────────────────────────────
      full_crud_entry(
        SurfaceContracts.Customer,
        "/v1/customers",
        "Customers",
        query_params: [query_param("name", "string", "Filter by name (contains)")]
      ),
      full_crud_entry(
        SurfaceContracts.Vendor,
        "/v1/vendors",
        "Vendors",
        query_params: [query_param("name", "string", "Filter by name (contains)")]
      ),
      full_crud_entry(
        ItemContract,
        "/v1/items",
        "Items",
        projection_entry_opts(ItemContract, ItemProjections,
          query_params: [
            query_param("name", "string", "Filter by name (contains)"),
            query_param("type", "string", "Filter by item type")
          ]
        )
      ),
      full_crud_entry(
        CanonicalExpenseContract,
        "/v1/expenses",
        "Expenses",
        projection_entry_opts(CanonicalExpenseContract, ExpenseProjections,
          custom_actions: document_lifecycle_actions(),
          command_idempotency?: true,
          query_params: [
            query_param("status", "string", "Filter by approval status"),
            query_param("start_date", "string", "Filter by expense_date >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by expense_date <= (YYYY-MM-DD)")
          ]
        )
      ),
      full_crud_entry(
        CanonicalSalesReceiptContract,
        "/v1/sales_receipts",
        "Sales Receipts",
        projection_entry_opts(CanonicalSalesReceiptContract, SalesReceiptProjections,
          custom_actions: document_lifecycle_actions(),
          query_params: [query_param("status", "string", "Filter by status")]
        )
      ),
      full_crud_entry(
        CanonicalVendorBillContract,
        "/v1/vendor_bills",
        "Vendor Bills",
        projection_entry_opts(CanonicalVendorBillContract, VendorBillProjections,
          custom_actions: document_lifecycle_actions(),
          query_params: [
            query_param("status", "string", "Filter by approval status"),
            query_param("proof", "string", "Filter by proof (invoice or receipt)"),
            query_param("start_date", "string", "Filter by bill_date >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by bill_date <= (YYYY-MM-DD)")
          ]
        )
      ),
      full_crud_entry(
        CanonicalCreditMemoContract,
        "/v1/credit_memos",
        "Credit Memos",
        projection_entry_opts(CanonicalCreditMemoContract, CreditMemoProjections,
          custom_actions: document_lifecycle_actions(),
          input_schema: credit_memo_create_input_schema(),
          update_input_schema: credit_memo_update_input_schema(),
          query_params: [
            query_param("status", "string", "Filter by application status"),
            query_param("approval_status", "string", "Filter by approval status")
          ]
        )
      ),
      full_crud_entry(
        CanonicalInvoiceContract,
        "/v1/invoices",
        "Invoices",
        projection_entry_opts(CanonicalInvoiceContract, InvoiceProjections,
          custom_actions:
            document_lifecycle_actions() ++
              [
                custom_action("mark_paid", "Mark a draft invoice paid"),
                custom_action(
                  "confirm",
                  "Deprecated alias for marking a draft invoice paid",
                  :post,
                  deprecated: true
                )
              ],
          command_idempotency?: true,
          lifecycle_command_idempotency?: true,
          delete_description:
            "Tombstones any non-void Invoice, including approved or paid Invoices. " <>
              "This can reverse posted journal entries. The Invoice remains readable with " <>
              "status `void`; a new command against that void Invoice returns `409 Conflict`.",
          query_params: [
            query_param("status", "string", "Filter by status"),
            query_param("customer_id", "string", "Filter by customer ID"),
            query_param("start_date", "string", "Filter by document_date >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by document_date <= (YYYY-MM-DD)")
          ],
          input_schema: invoice_input_schema(),
          schema_name: "Invoice",
          object_name: "invoice"
        )
      ),
      full_crud_entry(
        SurfaceContracts.JournalEntry,
        "/v1/journal_entries",
        "Journal Entries",
        custom_actions: [custom_action("confirm", "Confirm a draft journal entry")],
        input_schema: CanonicalJournalEntryContract.json_schema(),
        record_schema: CanonicalJournalEntryContract.json_schema()
      ),

      # ── Read + Create ──────────────────────────────────────────────
      entry(
        SurfaceContracts.Account,
        "/v1/accounts",
        "Accounts",
        [:index, :create, :show, :update],
        query_params: [
          query_param("as_of_date", "string", "Balance as of date (YYYY-MM-DD)"),
          query_param("type", "string", "Filter by account type"),
          query_param("active", "boolean", "Filter by active status")
        ],
        index_response_schema: account_index_response_schema(),
        show_response_schema: account_show_response_schema()
      ),
      full_crud_entry(
        QuoteContract,
        "/v1/quotes",
        "Quotes",
        projection_entry_opts(QuoteContract, QuoteProjections,
          query_params: [
            query_param("status", "string", "Filter by status"),
            query_param("approval_status", "string", "Filter by approval status"),
            query_param("customer_id", "string", "Filter by customer UUID"),
            query_param("start_date", "string", "Filter by issued_at >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by issued_at <= (YYYY-MM-DD)")
          ]
        )
      ),
      full_crud_entry(
        PurchaseOrderContract,
        "/v1/purchase_orders",
        "Purchase Orders",
        projection_entry_opts(PurchaseOrderContract, PurchaseOrderProjections,
          query_params: [
            query_param("approval_status", "string", "Filter by approval status"),
            query_param("vendor_id", "string", "Filter by vendor UUID"),
            query_param("start_date", "string", "Filter by issued_at >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by issued_at <= (YYYY-MM-DD)")
          ]
        )
      ),
      full_crud_entry(
        VendorCreditContract,
        "/v1/vendor_credits",
        "Vendor Credits",
        projection_entry_opts(VendorCreditContract, VendorCreditProjections,
          query_params: [
            query_param("status", "string", "Filter by display status"),
            query_param("approval_status", "string", "Filter by approval status"),
            query_param("application_status", "string", "Filter by application status"),
            query_param("vendor_id", "string", "Filter by vendor UUID"),
            query_param("start_date", "string", "Filter by credit_date >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by credit_date <= (YYYY-MM-DD)")
          ]
        )
      ),
      full_crud_entry(
        RefundReceiptContract,
        "/v1/refund_receipts",
        "Refund Receipts",
        projection_entry_opts(RefundReceiptContract, RefundReceiptProjections,
          query_params: [
            query_param("status", "string", "Filter by status"),
            query_param("customer_id", "string", "Filter by customer UUID"),
            query_param("payment_id", "string", "Filter by payment reference"),
            query_param("start_date", "string", "Filter by refund_date >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by refund_date <= (YYYY-MM-DD)")
          ]
        )
      ),
      full_crud_entry(
        SalesOrderContract,
        "/v1/sales_orders",
        "Sales Orders",
        projection_entry_opts(SalesOrderContract, SalesOrderProjections,
          query_params: [
            query_param("status", "string", "Filter by status"),
            query_param("customer_id", "string", "Filter by customer UUID"),
            query_param("start_date", "string", "Filter by issued_at >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by issued_at <= (YYYY-MM-DD)")
          ]
        )
      ),
      full_crud_entry(
        CanonicalBankTransferContract,
        "/v1/bank_transfers",
        "Bank Transfers",
        projection_entry_opts(CanonicalBankTransferContract, BankTransferProjections,
          query_params: [
            query_param("status", "string", "Filter by status"),
            query_param("start_date", "string", "Filter by transfer_date >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by transfer_date <= (YYYY-MM-DD)"),
            query_param("from_account_id", "string", "Filter by source account ID"),
            query_param("to_account_id", "string", "Filter by destination account ID")
          ]
        )
      ),
      full_crud_entry(
        CanonicalBillPaymentContract,
        "/v1/bill_payments",
        "Bill Payments",
        projection_entry_opts(CanonicalBillPaymentContract, BillPaymentProjections,
          query_params: [query_param("status", "string", "Filter by status")]
        )
      ),
      full_crud_entry(
        CanonicalDepositContract,
        "/v1/deposits",
        "Deposits",
        projection_entry_opts(CanonicalDepositContract, DepositProjections,
          query_params: [
            query_param("status", "string", "Filter by status"),
            query_param("start_date", "string", "Filter by deposit_date >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by deposit_date <= (YYYY-MM-DD)")
          ]
        )
      ),
      read_create_entry(
        CanonicalPaymentContract,
        "/v1/payments",
        "Payments",
        projection_entry_opts(CanonicalPaymentContract, PaymentProjections,
          custom_actions: [custom_action("confirm", "Confirm a draft payment")],
          query_params: [
            query_param("status", "string", "Filter by status"),
            query_param("invoice_id", "string", "Filter by invoice reference"),
            query_param("start_date", "string", "Filter by occurred_at >= (YYYY-MM-DD)"),
            query_param("end_date", "string", "Filter by occurred_at <= (YYYY-MM-DD)")
          ]
        )
      ),

      # ── Read Only ──────────────────────────────────────────────────
      read_only_entry(
        SurfaceContracts.BankAccount,
        "/v1/bank/accounts",
        "Banking",
        custom_actions: [
          custom_action("sync", "Trigger a sync for this bank account", :post,
            required_scopes: ["banking:write"]
          )
        ],
        read_scopes: ["banking:read"],
        write_scopes: ["banking:write"]
      ),
      read_only_entry(
        SurfaceContracts.BankTransaction,
        "/v1/bank/transactions",
        "Banking",
        custom_actions: [
          custom_action("categorize", "Categorize a bank transaction"),
          custom_action("reconcile", "Reconcile a bank transaction"),
          custom_action("unreconcile", "Unreconcile a bank transaction")
        ],
        query_params: [
          query_param("bank_account_id", "string", "Filter by bank account ID"),
          query_param("status", "string", "Filter by status")
        ]
      )
    ]
  end

  defp full_crud_entry(contract, path_prefix, tag, opts) do
    entry(contract, path_prefix, tag, @full_crud_ops, opts)
  end

  defp read_create_entry(contract, path_prefix, tag, opts) do
    entry(contract, path_prefix, tag, @read_create_ops, opts)
  end

  defp read_only_entry(contract, path_prefix, tag, opts) do
    entry(contract, path_prefix, tag, @read_only_ops, opts)
  end

  defp entry(contract, path_prefix, tag, operations, opts) do
    @entry_defaults
    |> Map.merge(%{
      contract: contract,
      path_prefix: path_prefix,
      tag: tag,
      operations: operations
    })
    |> Map.merge(Map.new(opts))
  end

  defp custom_action(action, description, method \\ :post, opts \\ []) do
    %{
      action: action,
      method: method,
      description: description,
      required_scopes: Keyword.get(opts, :required_scopes),
      scope_mode: Keyword.get(opts, :scope_mode),
      deprecated: Keyword.get(opts, :deprecated, false)
    }
  end

  defp document_lifecycle_actions do
    [
      custom_action("submit", "Submit a document for approval"),
      custom_action("approve", "Approve a pending document"),
      custom_action("reject", "Reject a pending document"),
      custom_action("void", "Void a document")
    ]
  end

  defp query_param(name, type, description) do
    %{name: name, type: type, description: description}
  end

  @doc "Returns manual path definitions for non-contract routes (reports, etc.)."
  @spec manual_paths() :: map()
  def manual_paths do
    %{
      "/v1/reports/trial_balance" => %{
        "get" =>
          secured_operation("Reports", "Get trial balance report", "getTrialBalance",
            parameters: [date_query_param("as_of_date", "Report as-of date (YYYY-MM-DD)")],
            success_description: "Trial balance data",
            success_schema: trial_balance_response_schema()
          )
      },
      "/v1/reports/trial_balance/export" => %{
        "post" =>
          secured_operation("Reports", "Export trial balance CSV", "exportTrialBalance",
            parameters: [date_query_param("as_of_date", "Report as-of date (YYYY-MM-DD)")],
            success_description: "Trial balance export",
            success_status: "201",
            success_schema: export_response_schema()
          )
      },
      "/v1/reports/income_statement" => %{
        "get" =>
          secured_operation(
            "Reports",
            "Get income statement (profit & loss)",
            "getIncomeStatement",
            parameters: [
              date_query_param("start_date", "Period start date"),
              date_query_param("end_date", "Period end date")
            ],
            success_description: "Income statement data",
            success_schema: income_statement_response_schema()
          )
      },
      "/v1/reports/income_statement/export" => %{
        "post" =>
          secured_operation("Reports", "Export income statement CSV", "exportIncomeStatement",
            parameters: [
              date_query_param("start_date", "Period start date"),
              date_query_param("end_date", "Period end date")
            ],
            success_description: "Income statement export",
            success_status: "201",
            success_schema: export_response_schema()
          )
      },
      "/v1/reports/income_statement/export_pdf" => %{
        "post" =>
          secured_operation(
            "Reports",
            "Export income statement PDF",
            "exportIncomeStatementPdf",
            parameters: [
              date_query_param("start_date", "Period start date"),
              date_query_param("end_date", "Period end date")
            ],
            success_description: "Income statement PDF export",
            success_status: "201",
            success_schema: export_response_schema()
          )
      },
      "/v1/reports/balance_sheet" => %{
        "get" =>
          secured_operation("Reports", "Get balance sheet", "getBalanceSheet",
            parameters: [date_query_param("as_of_date", "Report as-of date (YYYY-MM-DD)")],
            success_description: "Balance sheet data",
            success_schema: balance_sheet_response_schema()
          )
      },
      "/v1/reports/balance_sheet/export" => %{
        "post" =>
          secured_operation("Reports", "Export balance sheet CSV", "exportBalanceSheet",
            parameters: [date_query_param("as_of_date", "Report as-of date (YYYY-MM-DD)")],
            success_description: "Balance sheet export",
            success_status: "201",
            success_schema: export_response_schema()
          )
      },
      "/v1/reports/balance_sheet/export_pdf" => %{
        "post" =>
          secured_operation("Reports", "Export balance sheet PDF", "exportBalanceSheetPdf",
            parameters: [date_query_param("as_of_date", "Report as-of date (YYYY-MM-DD)")],
            success_description: "Balance sheet PDF export",
            success_status: "201",
            success_schema: export_response_schema()
          )
      },
      "/v1/reports/cash_flow" => %{
        "get" =>
          secured_operation("Reports", "Get cash-flow statement", "getCashFlow",
            parameters: [
              date_query_param("start_date", "Period start date"),
              date_query_param("end_date", "Period end date")
            ],
            success_description: "Cash-flow statement data",
            success_schema: cash_flow_response_schema()
          )
      },
      "/v1/reports/cash_flow/export" => %{
        "post" =>
          secured_operation("Reports", "Export cash-flow statement CSV", "exportCashFlow",
            parameters: [
              date_query_param("start_date", "Period start date"),
              date_query_param("end_date", "Period end date")
            ],
            success_description: "Cash-flow statement export",
            success_status: "201",
            success_schema: export_response_schema()
          )
      },
      "/v1/reports/cash_flow/export_pdf" => %{
        "post" =>
          secured_operation(
            "Reports",
            "Export cash-flow statement PDF",
            "exportCashFlowPdf",
            parameters: [
              date_query_param("start_date", "Period start date"),
              date_query_param("end_date", "Period end date")
            ],
            success_description: "Cash-flow statement PDF export",
            success_status: "201",
            success_schema: export_response_schema()
          )
      },
      "/v1/recurring_templates" => %{
        "get" =>
          secured_operation("Recurring", "List recurring templates", "listRecurringTemplates",
            parameters:
              pagination_parameters() ++
                [
                  query_parameter("entity_type", "string", "Filter by invoice or vendor_bill"),
                  query_parameter("active", "boolean", "Filter by active status")
                ],
            success_description: "Recurring template list",
            success_schema: recurring_template_list_response_schema(),
            required_scopes: ["finance:read"]
          ),
        "post" =>
          secured_operation("Recurring", "Create recurring template", "createRecurringTemplate",
            request_body: json_request_body(recurring_template_create_schema()),
            success_description: "Created recurring template",
            success_status: "201",
            success_schema: recurring_template_response_schema(),
            required_scopes: ["finance:write"]
          )
      },
      "/v1/company" => %{
        "get" =>
          secured_operation("Company", "Get the company of the API key", "getCompany",
            success_description: "Company the key belongs to",
            success_schema: %{
              "type" => "object",
              "required" => ["object", "id", "name"],
              "properties" => %{
                "object" => %{"type" => "string", "enum" => ["company"]},
                "id" => %{"type" => "string", "format" => "uuid"},
                "name" => %{"type" => "string"}
              }
            },
            required_scopes: ["finance:read", "finance:write", "reports:read", "documents:write"],
            scope_mode: "any"
          )
      },
      "/v1/reports/vat_estimate" => %{
        "get" =>
          secured_operation(
            "Reports",
            "Estimate the VAT to pay over a period",
            "getVatEstimate",
            parameters: [
              query_parameter(
                "start_date",
                "string",
                "First document date included (YYYY-MM-DD)"
              ),
              query_parameter("end_date", "string", "Last document date included (YYYY-MM-DD)")
            ],
            success_description:
              "Cash estimate from document dates, not a VAT return: says what it does not cover",
            success_schema: %{
              "type" => "object",
              "required" => [
                "object",
                "start_date",
                "end_date",
                "basis",
                "currency",
                "collected",
                "deductible",
                "estimate",
                "documents",
                "drafts",
                "not_covered"
              ],
              "properties" => %{
                "object" => %{"type" => "string", "enum" => ["vat_estimate"]},
                "start_date" => %{"type" => "string", "format" => "date"},
                "end_date" => %{"type" => "string", "format" => "date"},
                "basis" => %{"type" => "string", "enum" => ["document_date"]},
                "currency" => %{"type" => "string"},
                "collected" => %{"type" => "string"},
                "deductible" => %{"type" => "string"},
                "estimate" => %{"type" => "string"},
                "documents" => %{"type" => "integer"},
                "drafts" => %{"type" => "integer"},
                "not_covered" => %{
                  "type" => "object",
                  "required" => [
                    "unknown_vat",
                    "reverse_charge",
                    "deduction_unset",
                    "other_currency"
                  ],
                  "properties" => %{
                    "unknown_vat" => %{"type" => "integer"},
                    "reverse_charge" => %{"type" => "integer"},
                    "deduction_unset" => %{"type" => "integer"},
                    "other_currency" => %{"type" => "integer"}
                  }
                }
              }
            },
            required_scopes: ["finance:read", "reports:read"],
            scope_mode: "any"
          )
      },
      "/v1/documents" => %{
        "get" =>
          secured_operation(
            "Documents",
            "Find a deposited document by reference, or list Qonto attachments",
            "listDocuments",
            parameters: [
              query_parameter("external_reference", "string", "Reference given at deposit"),
              query_parameter("source", "string", "`qonto`: list the Qonto attachments"),
              query_parameter("since", "string", "With `source=qonto`: first operation day"),
              query_parameter(
                "imported_since",
                "string",
                "With `source=qonto`: first link/import day (UTC, YYYY-MM-DD)"
              )
            ],
            success_description:
              "Deposited document; with `source=qonto`, a list (`data`) of documents, " <>
                "each with its `qonto` link (attachment ids, bank transaction, operation day, linked_at)",
            success_schema: document_status_response_schema(),
            required_scopes: ["documents:write", "finance:read"],
            scope_mode: "any"
          ),
        "post" =>
          secured_operation("Documents", "Deposit a document for extraction", "createDocument",
            request_body: json_request_body(document_create_schema()),
            success_description: "Deposited document (200 when the external reference exists)",
            success_status: "201",
            success_schema: document_response_schema(),
            required_scopes: ["documents:write"]
          )
      },
      "/v1/documents/{id}" => %{
        "get" =>
          secured_operation("Documents", "Get a deposited document", "getDocument",
            parameters: [path_param("id", "Document ID")],
            success_description: "Deposited document",
            success_schema: document_status_response_schema(),
            required_scopes: ["documents:write", "finance:read"],
            scope_mode: "any"
          )
      },
      "/v1/documents/{id}/content" => %{
        "get" =>
          secured_operation("Documents", "Download a Qonto attachment", "getDocumentContent",
            parameters: [path_param("id", "Document ID")],
            success_description: "Attachment bytes",
            success_content: %{
              "application/octet-stream" => %{
                "schema" => %{"type" => "string", "format" => "binary"}
              }
            },
            required_scopes: ["documents:write", "finance:read"],
            scope_mode: "any"
          )
      },
      "/v1/documents/{id}/approve" => %{
        "post" =>
          secured_operation(
            "Documents",
            "Approve an extracted purchase invoice or receipt as a vendor bill",
            "approveDocument",
            parameters: [path_param("id", "Document ID")],
            success_description:
              "Approved document; `merged` when it joined the vendor bill of the same purchase. " <>
                "409 `document_not_awaiting_review` (with the document `status`) or " <>
                "`probable_duplicate`; 422 `document_type_not_supported` or `no_expense_account`.",
            success_schema: document_approval_response_schema(),
            required_scopes: ["documents:write"]
          )
      },
      "/v1/attachments" => %{
        "get" =>
          secured_operation("Attachments", "List record attachments", "listAttachments",
            parameters: attachment_record_params(),
            success_description: "Attachment list",
            success_schema: attachment_list_response_schema()
          ),
        "post" =>
          secured_operation("Attachments", "Create record attachment", "createAttachment",
            request_body: json_request_body(attachment_create_schema()),
            success_description: "Created attachment",
            success_status: "201",
            success_schema: attachment_response_schema()
          )
      },
      "/v1/attachments/{id}" => %{
        "get" =>
          secured_operation("Attachments", "Get record attachment", "getAttachment",
            parameters:
              [path_param("id", "Attachment ID")] ++
                attachment_record_params() ++
                [query_parameter("include_content", "boolean", "Include base64 file content")],
            success_description: "Attachment",
            success_schema: attachment_response_schema()
          ),
        "delete" =>
          secured_operation("Attachments", "Delete record attachment", "deleteAttachment",
            parameters: [path_param("id", "Attachment ID")] ++ attachment_record_params(),
            success_description: "Deleted attachment",
            success_schema: attachment_deleted_response_schema()
          )
      },
      "/v1/attachments/{id}/download" => %{
        "get" =>
          secured_operation("Attachments", "Download record attachment", "downloadAttachment",
            parameters: [path_param("id", "Attachment ID")] ++ attachment_record_params(),
            success_description: "Attachment bytes",
            success_content: %{
              "application/octet-stream" => %{
                "schema" => %{"type" => "string", "format" => "binary"}
              }
            }
          )
      },
      "/v1/webhook_endpoints" => %{
        "get" =>
          secured_operation("Webhooks", "List outbound webhook endpoints", "listWebhookEndpoints",
            parameters: pagination_parameters(),
            success_description: "Webhook endpoint list",
            success_schema: webhook_endpoint_list_response_schema()
          ),
        "post" =>
          secured_operation(
            "Webhooks",
            "Create outbound webhook endpoint",
            "createWebhookEndpoint",
            request_body: json_request_body(webhook_endpoint_create_schema()),
            success_description: "Created webhook endpoint",
            success_status: "201",
            success_schema: webhook_endpoint_response_schema(include_secret?: true)
          )
      },
      "/v1/webhook_endpoints/{id}" => %{
        "delete" =>
          secured_operation(
            "Webhooks",
            "Delete outbound webhook endpoint",
            "deleteWebhookEndpoint",
            parameters: [path_param("id", "Webhook endpoint ID")],
            success_description: "Deleted webhook endpoint",
            success_schema: webhook_endpoint_deleted_response_schema()
          )
      },
      "/v1/datasets" => %{
        "get" =>
          secured_operation("Datasets", "List datasets", "listDatasets",
            parameters: [query_parameter("scope", "string", "Filter by dataset scope")],
            success_description: "Dataset list",
            success_schema: dataset_list_response_schema()
          )
      },
      "/v1/datasets/{id}" => %{
        "get" =>
          secured_operation("Datasets", "Get dataset metadata", "getDataset",
            parameters: [path_param("id", "Dataset ID")],
            success_description: "Dataset metadata",
            success_schema: dataset_response_schema()
          )
      },
      "/v1/datasets/{id}/data" => %{
        "get" =>
          secured_operation("Datasets", "Query dataset data", "queryDatasetData",
            parameters: [
              path_param("id", "Dataset ID"),
              query_parameter("format", "string", "Response format: json or csv"),
              query_parameter("limit", "integer", "Maximum number of rows"),
              query_parameter("offset", "integer", "Number of rows to skip")
            ],
            success_description: "Dataset query result",
            success_content: dataset_query_response_content()
          )
      },
      "/v1/datasets/{id}/export" => %{
        "post" =>
          secured_operation("Datasets", "Export dataset CSV", "exportDataset",
            parameters: [path_param("id", "Dataset ID")],
            success_description: "Dataset export",
            success_status: "201",
            success_schema: dataset_export_response_schema()
          )
      },
      "/v1/journal_entries/{id}/memo" => %{
        "patch" =>
          secured_operation(
            "Journal Entries",
            "Update journal entry memo",
            "updateJournalEntryMemo",
            parameters: [path_param("id", "Journal entry ID")],
            request_body:
              json_request_body(%{
                "type" => "object",
                "required" => ["memo"],
                "properties" => %{"memo" => %{"type" => "string"}}
              }),
            success_description: "Journal entry",
            success_schema: journal_entry_response_schema()
          )
      },
      "/v1/accounts/bulk" => %{
        "post" =>
          secured_operation(
            "Accounts",
            "Bulk create chart of accounts entries",
            "bulkCreateAccounts",
            request_body: json_request_body(bulk_accounts_request_schema()),
            success_description: "Bulk account creation result",
            success_schema: bulk_accounts_response_schema()
          )
      },
      "/v1/bank/transactions/pending" => %{
        "get" =>
          secured_operation(
            "Banking",
            "List pending bank transactions",
            "listPendingBankTransactions",
            parameters: pagination_parameters(),
            success_description: "List of pending transactions",
            success_schema: bank_transaction_list_response_schema()
          )
      },
      "/v1/bank/transactions/batch" => %{
        "post" =>
          secured_operation(
            "Banking",
            "Batch categorize bank transactions",
            "batchCategorizeBankTransactions",
            request_body: json_request_body(batch_categorize_transactions_schema()),
            success_description: "Batch result",
            success_schema: batch_result_response_schema()
          )
      },
      "/v1/bank/transactions/{id}/matches" => %{
        "get" =>
          secured_operation(
            "Banking",
            "List bank transaction match suggestions",
            "listBankTransactionMatches",
            parameters: [path_param("id", "Bank transaction ID")],
            success_description: "List of suggested document matches",
            success_schema: bank_transaction_match_list_response_schema()
          )
      }
    }
  end

  @doc "Common pagination and sort parameters for collection endpoints."
  def pagination_parameters do
    [
      %{
        "name" => "limit",
        "in" => "query",
        "schema" => %{"type" => "integer", "default" => 50, "maximum" => 200},
        "description" => "Maximum number of records to return"
      },
      %{
        "name" => "page",
        "in" => "query",
        "schema" => %{"type" => "integer", "default" => 1},
        "description" => "Page number"
      },
      %{
        "name" => "sort",
        "in" => "query",
        "schema" => %{"type" => "string"},
        "description" =>
          "Sort by a whitelisted field. Prefix with '-' for descending order, e.g. '-created_at'."
      }
    ]
  end

  defp secured_operation(tag, summary, operation_id, opts) do
    required_scopes =
      Keyword.get(opts, :required_scopes) || manual_required_scopes(tag, operation_id)

    scope_mode = Keyword.get(opts, :scope_mode)
    authorization_note = Keyword.get(opts, :authorization_note) || manual_authorization_note(tag)

    %{
      "tags" => [tag],
      "summary" => summary,
      "operationId" => operation_id,
      "responses" =>
        standard_responses(
          Keyword.fetch!(opts, :success_description),
          Keyword.get(opts, :success_status, "200"),
          Keyword.get(opts, :success_schema),
          Keyword.get(opts, :success_content)
        ),
      "security" => [%{"BearerAuth" => []}]
    }
    |> maybe_put("parameters", Keyword.get(opts, :parameters))
    |> maybe_put("requestBody", Keyword.get(opts, :request_body))
    |> put_scope_metadata(required_scopes, scope_mode)
    |> maybe_put("x-backfill-authorization-note", authorization_note)
  end

  defp standard_responses(success_description, success_status, success_schema, success_content) do
    success_response =
      cond do
        is_map(success_content) ->
          %{"description" => success_description, "content" => success_content}

        is_map(success_schema) ->
          %{
            "description" => success_description,
            "content" => json_content(success_schema)
          }

        true ->
          %{"description" => success_description}
      end

    %{
      to_string(success_status) => success_response,
      "401" => error_response("Unauthorized"),
      "403" => error_response("Forbidden"),
      "422" => error_response("Validation error")
    }
  end

  defp manual_required_scopes("Reports", _operation_id), do: ["reports:read"]
  defp manual_required_scopes("Datasets", _operation_id), do: ["reports:read"]
  defp manual_required_scopes("Accounts", _operation_id), do: ["finance:write"]
  defp manual_required_scopes("Journal Entries", _operation_id), do: ["finance:write"]

  defp manual_required_scopes("Attachments", _operation_id), do: nil

  defp manual_required_scopes("Banking", operation_id)
       when operation_id in ["listPendingBankTransactions", "listBankTransactionMatches"],
       do: ["finance:read"]

  defp manual_required_scopes("Banking", _operation_id), do: ["finance:write"]

  defp manual_required_scopes("Webhooks", "listWebhookEndpoints"), do: ["connectors:read"]
  defp manual_required_scopes("Webhooks", _operation_id), do: ["connectors:write"]

  defp manual_required_scopes(_tag, _operation_id), do: nil

  defp manual_authorization_note("Attachments") do
    "Requires read or write access to the owning record identified by record_type and record_id."
  end

  defp manual_authorization_note(_tag), do: nil

  defp put_scope_metadata(operation, nil, _scope_mode), do: operation

  defp put_scope_metadata(operation, scopes, scope_mode) do
    operation
    |> Map.put("x-backfill-required-scopes", List.wrap(scopes))
    |> maybe_put("x-backfill-scope-mode", scope_mode)
  end

  defp json_content(schema) do
    %{
      "application/json" => %{
        "schema" => schema
      }
    }
  end

  defp error_response(description) do
    %{
      "description" => description,
      "content" => json_content(%{"$ref" => "#/components/schemas/ErrorResponse"})
    }
  end

  defp date_query_param(name, description) do
    %{
      "name" => name,
      "in" => "query",
      "schema" => %{"type" => "string", "format" => "date"},
      "description" => description
    }
  end

  defp query_parameter(name, type, description) do
    %{
      "name" => name,
      "in" => "query",
      "schema" => %{"type" => type},
      "description" => description
    }
  end

  defp path_param(name, description) do
    %{
      "name" => name,
      "in" => "path",
      "required" => true,
      "schema" => %{"type" => "string"},
      "description" => description
    }
  end

  defp json_request_body(schema) do
    %{
      "required" => true,
      "content" => %{
        "application/json" => %{
          "schema" => schema
        }
      }
    }
  end

  defp attachment_record_params do
    [
      query_parameter("record_type", "string", "Attached record type"),
      query_parameter("record_id", "string", "Attached record ID")
    ]
  end

  defp recurring_template_create_schema do
    %{
      "type" => "object",
      "required" => ["name", "entity_type", "document_payload"],
      "properties" => %{
        "name" => %{"type" => "string"},
        "entity_type" => %{"type" => "string", "enum" => ["invoice", "vendor_bill"]},
        "mode" => %{"type" => "string", "enum" => ["scheduled", "reminder"]},
        "frequency" => %{"type" => "string", "enum" => ["daily", "weekly", "monthly", "yearly"]},
        "time_of_day" => %{"type" => "string", "description" => "UTC time in HH:MM"},
        "day_of_week" => %{"type" => "string"},
        "day_of_month" => %{"type" => "integer", "minimum" => 1, "maximum" => 31},
        "month" => %{"type" => "string"},
        "schedule" => %{"type" => "string", "description" => "Advanced cron expression override"},
        "start_date" => %{"type" => "string", "format" => "date"},
        "end_type" => %{"type" => "string", "enum" => ["never", "on_date", "after_count"]},
        "end_date" => %{"type" => "string", "format" => "date"},
        "max_occurrences" => %{"type" => "integer", "minimum" => 1},
        "document_payload" => %{
          "type" => "object",
          "description" => "Canonical invoice or vendor bill payload",
          "additionalProperties" => true
        }
      }
    }
  end

  defp recurring_template_data_schema do
    %{
      "type" => "object",
      "additionalProperties" => false,
      "properties" => %{
        "id" => uuid_schema(),
        "name" => %{"type" => "string"},
        "entity_type" => %{"type" => "string", "enum" => ["invoice", "vendor_bill"]},
        "mode" => %{"type" => "string", "enum" => ["scheduled", "reminder"]},
        "schedule" => %{"type" => "string"},
        "schedule_label" => %{"type" => "string"},
        "payload" => %{"type" => "object", "additionalProperties" => true},
        "next_run_at" => nullable_datetime_schema(),
        "last_run_at" => nullable_datetime_schema(),
        "start_date" => nullable_date_schema(),
        "end_type" => %{"type" => "string", "enum" => ["never", "on_date", "after_count"]},
        "end_date" => nullable_date_schema(),
        "max_occurrences" => %{"type" => ["integer", "null"]},
        "occurrence_count" => %{"type" => "integer"},
        "active" => %{"type" => "boolean"},
        "created_at" => nullable_datetime_schema(),
        "updated_at" => nullable_datetime_schema()
      }
    }
  end

  defp recurring_template_response_schema do
    %{
      "type" => "object",
      "required" => ["id", "object", "data"],
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["recurring_template"]},
        "data" => recurring_template_data_schema()
      }
    }
  end

  defp recurring_template_list_response_schema do
    %{
      "type" => "object",
      "required" => ["object", "data", "pagination"],
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["list"]},
        "data" => %{"type" => "array", "items" => recurring_template_response_schema()},
        "pagination" => pagination_schema()
      }
    }
  end

  defp document_create_schema do
    %{
      "type" => "object",
      "required" => ["filename", "content_type", "base64_content", "external_reference"],
      "properties" => %{
        "filename" => %{"type" => "string", "maxLength" => 255},
        "content_type" => %{
          "type" => "string",
          "enum" => ["application/pdf", "image/jpeg", "image/png", "image/webp"]
        },
        "base64_content" => %{"type" => "string"},
        "external_reference" => %{"type" => "string", "minLength" => 1, "maxLength" => 255},
        "document_type_hint" => %{"type" => "string", "enum" => ["invoice", "receipt", "quote"]},
        "source" => %{"type" => "object", "additionalProperties" => true}
      }
    }
  end

  defp document_response_schema do
    %{
      "type" => "object",
      "required" => ["id", "object", "external_reference", "status"],
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["document"]},
        "external_reference" => %{"type" => "string"},
        "status" => %{
          "type" => "string",
          "enum" => ["processing", "failed", "awaiting_review", "approved", "dismissed"]
        }
      }
    }
  end

  defp document_status_response_schema do
    schema = document_response_schema()

    properties =
      Map.merge(schema["properties"], %{
        "record_type" => nullable_string_schema(),
        "record_id" => nullable_string_schema(),
        "proof" => %{"type" => ["string", "null"], "enum" => ["invoice", "receipt", nil]}
      })

    Map.put(schema, "properties", properties)
  end

  defp document_approval_response_schema do
    schema = document_status_response_schema()
    put_in(schema, ["properties", "merged"], %{"type" => "boolean"})
  end

  defp attachment_create_schema do
    %{
      "type" => "object",
      "required" => ["record_type", "record_id", "filename", "content_type", "base64_content"],
      "properties" => %{
        "record_type" => %{"type" => "string"},
        "record_id" => uuid_schema(),
        "filename" => %{"type" => "string"},
        "content_type" => %{"type" => "string"},
        "base64_content" => %{"type" => "string"},
        "kind" => %{"type" => "string"},
        "title" => %{"type" => "string"},
        "description" => %{"type" => "string"},
        "source" => %{"type" => "string"}
      }
    }
  end

  defp attachment_entry_schema do
    %{
      "type" => "object",
      "additionalProperties" => true,
      "properties" => %{
        "id" => uuid_schema(),
        "filename" => %{"type" => "string"},
        "content_type" => %{"type" => "string"},
        "byte_size" => %{"type" => "integer"},
        "kind" => nullable_string_schema(),
        "title" => nullable_string_schema(),
        "description" => nullable_string_schema(),
        "source" => nullable_string_schema(),
        "base64_content" => nullable_string_schema()
      }
    }
  end

  defp attachment_response_schema do
    %{
      "type" => "object",
      "required" => ["id", "object", "data"],
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["attachment"]},
        "data" => attachment_entry_schema()
      }
    }
  end

  defp attachment_list_response_schema do
    %{
      "type" => "object",
      "required" => ["object", "data", "pagination"],
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["list"]},
        "data" => %{"type" => "array", "items" => attachment_entry_schema()},
        "pagination" => pagination_schema(),
        "count" => %{"type" => "integer"}
      }
    }
  end

  defp attachment_deleted_response_schema do
    %{
      "type" => "object",
      "required" => ["id", "object", "deleted"],
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["attachment"]},
        "deleted" => %{"type" => "boolean"}
      }
    }
  end

  defp webhook_endpoint_create_schema do
    %{
      "type" => "object",
      "required" => ["url", "event_types"],
      "properties" => %{
        "url" => %{"type" => "string", "format" => "uri"},
        "description" => nullable_string_schema(),
        "event_types" => %{
          "type" => "array",
          "items" => %{"type" => "string"},
          "description" =>
            "Event types to deliver. Use '*' for all supported outbound webhook events."
        }
      }
    }
  end

  defp webhook_endpoint_response_schema(opts \\ []) do
    %{
      "type" => "object",
      "required" => ["id", "object", "data"],
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["webhook_endpoint"]},
        "data" => webhook_endpoint_data_schema(opts)
      }
    }
  end

  defp webhook_endpoint_list_response_schema do
    %{
      "type" => "object",
      "required" => ["object", "data", "pagination"],
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["list"]},
        "data" => %{"type" => "array", "items" => webhook_endpoint_response_schema()},
        "pagination" => pagination_schema()
      }
    }
  end

  defp webhook_endpoint_deleted_response_schema do
    %{
      "type" => "object",
      "required" => ["id", "object", "deleted"],
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["webhook_endpoint"]},
        "deleted" => %{"type" => "boolean"}
      }
    }
  end

  defp webhook_endpoint_data_schema(opts) do
    properties = %{
      "url" => %{"type" => "string", "format" => "uri"},
      "description" => nullable_string_schema(),
      "event_types" => %{"type" => "array", "items" => %{"type" => "string"}},
      "secret_prefix" => %{"type" => "string"},
      "status" => %{"type" => "string"},
      "last_success_at" => nullable_datetime_schema(),
      "last_failure_at" => nullable_datetime_schema(),
      "created_at" => %{"type" => "string", "format" => "date-time"},
      "updated_at" => %{"type" => "string", "format" => "date-time"}
    }

    properties =
      if Keyword.get(opts, :include_secret?, false) do
        Map.put(properties, "secret", %{
          "type" => "string",
          "description" => "Standard Webhooks signing secret. Returned only on creation."
        })
      else
        properties
      end

    %{"type" => "object", "properties" => properties}
  end

  defp batch_categorize_transactions_schema do
    %{
      "type" => "object",
      "properties" => %{
        "transactions" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "id" => %{"type" => "string"},
              "transaction_type" => %{"type" => "string"},
              "expense_account_id" => %{"type" => "string", "format" => "uuid"},
              "revenue_account_id" => %{"type" => "string", "format" => "uuid"},
              "transfer_account_id" => %{"type" => "string", "format" => "uuid"},
              "action" => %{"type" => "string", "enum" => ["categorize", "exclude"]},
              "exclude_reason" => %{"type" => "string"}
            }
          }
        }
      }
    }
  end

  defp bulk_accounts_request_schema do
    %{
      "type" => "object",
      "required" => ["accounts"],
      "properties" => %{
        "accounts" => %{
          "type" => "array",
          "minItems" => 1,
          "items" => SurfaceContracts.Account.json_schema()
        }
      }
    }
  end

  defp bulk_accounts_response_schema do
    %{
      "type" => "object",
      "required" => ["object", "data"],
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["bulk_result"]},
        "data" => %{
          "type" => "object",
          "required" => ["processed", "succeeded", "failed", "results"],
          "properties" => %{
            "processed" => %{"type" => "integer"},
            "succeeded" => %{"type" => "integer"},
            "failed" => %{"type" => "integer"},
            "results" => %{
              "type" => "array",
              "items" => %{
                "type" => "object",
                "required" => ["index", "status"],
                "properties" => %{
                  "index" => %{"type" => "integer"},
                  "status" => %{"type" => "string", "enum" => ["success", "error"]},
                  "account" => %{"type" => "object"},
                  "reason" => %{"type" => "object"}
                }
              }
            }
          }
        }
      }
    }
  end

  defp trial_balance_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["report"]},
        "report_type" => %{"type" => "string", "enum" => ["trial_balance"]},
        "tenant_id" => uuid_schema(),
        "as_of_date" => date_schema(),
        "rows" => %{
          "type" => "array",
          "items" => %{
            "type" => "object",
            "properties" => %{
              "account_id" => uuid_schema(),
              "account_code" => nullable_string_schema(),
              "account_name" => %{"type" => "string"},
              "account_type" => %{"type" => "string"},
              "debit_total" => decimal_string_schema(),
              "credit_total" => decimal_string_schema(),
              "net_debit" => decimal_string_schema(),
              "net_credit" => decimal_string_schema()
            },
            "required" => [
              "account_id",
              "account_name",
              "account_type",
              "debit_total",
              "credit_total",
              "net_debit",
              "net_credit"
            ]
          }
        },
        "totals" => debit_credit_totals_schema(),
        "balanced" => %{"type" => "boolean"}
      },
      "required" => ["object", "report_type", "tenant_id", "as_of_date", "rows", "totals"]
    }
  end

  defp income_statement_response_schema do
    report_schema("income_statement", %{
      "start_date" => date_schema(),
      "end_date" => date_schema(),
      "accounting_method" => %{"type" => "string"},
      "income" => report_section_schema(),
      "cogs" => report_section_schema(),
      "gross_profit" => decimal_string_schema(),
      "expenses" => report_section_schema(),
      "net_income" => decimal_string_schema()
    })
  end

  defp balance_sheet_response_schema do
    report_schema("balance_sheet", %{
      "as_of_date" => date_schema(),
      "accounting_method" => %{"type" => "string"},
      "assets" => report_section_schema(),
      "liabilities" => report_section_schema(),
      "equity" => report_section_schema(),
      "total_assets" => decimal_string_schema(),
      "total_liabilities" => decimal_string_schema(),
      "total_equity" => decimal_string_schema(),
      "balanced" => %{"type" => "boolean"}
    })
  end

  defp cash_flow_response_schema do
    report_schema("cash_flow", %{
      "start_date" => date_schema(),
      "end_date" => date_schema(),
      "accounting_method" => %{"type" => "string"},
      "net_income" => decimal_string_schema(),
      "operating" => %{
        "type" => "object",
        "properties" => %{
          "adjustments" => %{"type" => "array", "items" => cash_flow_row_schema()},
          "working_capital" => %{"type" => "array", "items" => cash_flow_row_schema()},
          "total" => decimal_string_schema()
        }
      },
      "investing" => cash_flow_section_schema(),
      "financing" => cash_flow_section_schema(),
      "net_change_in_cash" => decimal_string_schema(),
      "beginning_cash" => decimal_string_schema(),
      "ending_cash" => decimal_string_schema(),
      "actual_change_in_cash" => decimal_string_schema(),
      "reconciled" => %{"type" => "boolean"},
      "reconciliation_difference" => decimal_string_schema()
    })
  end

  defp report_schema(report_type, properties) do
    %{
      "type" => "object",
      "properties" =>
        Map.merge(
          %{
            "object" => %{"type" => "string", "enum" => ["report"]},
            "report_type" => %{"type" => "string", "enum" => [report_type]},
            "tenant_id" => uuid_schema()
          },
          properties
        ),
      "required" => ["object", "report_type", "tenant_id"]
    }
  end

  defp report_section_schema do
    %{
      "type" => "object",
      "additionalProperties" => true,
      "properties" => %{
        "name" => %{"type" => "string"},
        "total" => decimal_string_schema(),
        "rows" => %{"type" => "array", "items" => %{"type" => "object"}}
      }
    }
  end

  defp cash_flow_section_schema do
    %{
      "type" => "object",
      "properties" => %{
        "rows" => %{"type" => "array", "items" => cash_flow_row_schema()},
        "total" => decimal_string_schema()
      }
    }
  end

  defp cash_flow_row_schema do
    %{
      "type" => "object",
      "properties" => %{
        "account_id" => uuid_schema(),
        "account_code" => nullable_string_schema(),
        "account_name" => nullable_string_schema(),
        "account_type" => nullable_string_schema(),
        "account_sub_type" => nullable_string_schema(),
        "section" => %{"type" => "string"},
        "opening_balance" => decimal_string_schema(),
        "closing_balance" => decimal_string_schema(),
        "delta" => decimal_string_schema(),
        "amount" => decimal_string_schema()
      }
    }
  end

  defp export_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["export"]},
        "download_url" => %{"type" => "string"},
        "report_type" => %{"type" => "string"},
        "format" => %{"type" => "string"}
      },
      "required" => ["id", "object", "download_url"]
    }
  end

  defp dataset_list_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["list"]},
        "data" => %{"type" => "array", "items" => dataset_response_schema()}
      },
      "required" => ["object", "data"]
    }
  end

  defp dataset_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["dataset"]},
        "data" => %{
          "type" => "object",
          "additionalProperties" => true,
          "properties" => %{
            "name" => %{"type" => "string"},
            "description" => nullable_string_schema(),
            "scope" => %{"type" => "string"},
            "schema_version" => %{"type" => "integer"},
            "filters" => %{"type" => "object"},
            "sort" => %{"type" => "array", "items" => %{"type" => "object"}},
            "columns" => %{"type" => "array", "items" => %{"type" => "string"}},
            "temporal_params" => %{"type" => "object"},
            "is_default" => %{"type" => "boolean"},
            "json_schema" => %{"type" => "object"}
          }
        }
      },
      "required" => ["id", "object", "data"]
    }
  end

  defp dataset_query_response_content do
    Map.merge(json_content(dataset_query_response_schema()), %{
      "text/csv" => %{
        "schema" => %{"type" => "string"}
      }
    })
  end

  defp dataset_query_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["dataset_query"]},
        "data" => %{"type" => "array", "items" => %{"type" => "object"}},
        "pagination" => offset_pagination_schema(),
        "meta" => %{
          "type" => "object",
          "properties" => %{
            "total_count" => %{"type" => "integer"},
            "limit" => %{"type" => "integer"},
            "offset" => %{"type" => "integer"},
            "has_more" => %{"type" => "boolean"}
          },
          "required" => ["total_count", "limit", "offset", "has_more"]
        }
      },
      "required" => ["object", "data", "pagination", "meta"]
    }
  end

  defp dataset_export_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["export"]},
        "data" => %{
          "type" => "object",
          "properties" => %{
            "download_url" => %{"type" => "string"},
            "dataset_id" => uuid_schema(),
            "dataset_name" => %{"type" => "string"},
            "row_count" => %{"type" => "integer"}
          },
          "required" => ["download_url", "dataset_id", "dataset_name", "row_count"]
        }
      },
      "required" => ["id", "object", "data"]
    }
  end

  defp journal_entry_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["journal_entry"]},
        "data" => %{
          "type" => "object",
          "properties" => %{
            "entry_date" => date_schema(),
            "entry_number" => nullable_string_schema(),
            "memo" => nullable_string_schema(),
            "status" => %{"type" => "string"},
            "posted_at" => %{"type" => ["string", "null"], "format" => "date-time"},
            "lines" => %{"type" => "array", "items" => journal_entry_line_schema()},
            "totals" => debit_credit_totals_schema()
          }
        }
      },
      "required" => ["id", "object", "data"]
    }
  end

  defp journal_entry_line_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => uuid_schema(),
        "line_number" => %{"type" => "integer"},
        "account_id" => uuid_schema(),
        "account_code" => nullable_string_schema(),
        "account_name" => nullable_string_schema(),
        "debit_amount" => nullable_string_schema(),
        "credit_amount" => nullable_string_schema(),
        "class_id" => nullable_uuid_schema(),
        "location_id" => nullable_uuid_schema(),
        "dimensions" => %{"type" => "object"},
        "memo" => nullable_string_schema()
      },
      "required" => ["id", "line_number", "account_id"]
    }
  end

  defp bank_transaction_list_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["list"]},
        "data" => %{"type" => "array", "items" => bank_transaction_response_schema()},
        "total_pending" => %{"type" => "integer"},
        "pagination" => pagination_schema()
      },
      "required" => ["object", "data", "pagination"]
    }
  end

  defp bank_transaction_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "id" => uuid_schema(),
        "object" => %{"type" => "string", "enum" => ["bank_transaction"]},
        "data" => %{"type" => "object", "additionalProperties" => true}
      },
      "required" => ["id", "object", "data"]
    }
  end

  defp bank_transaction_match_list_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["list"]},
        "data" => %{"type" => "array", "items" => bank_transaction_match_schema()},
        "pagination" => pagination_schema()
      },
      "required" => ["object", "data", "pagination"]
    }
  end

  defp bank_transaction_match_schema do
    %{
      "type" => "object",
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["bank_transaction_match"]},
        "document_type" => %{
          "type" => "string",
          "enum" => ["invoice", "vendor_bill", "expense"]
        },
        "document_id" => uuid_schema(),
        "match_key" => %{"type" => "string"},
        "confidence" => %{"type" => "number"},
        "match_reasons" => %{"type" => "array", "items" => %{"type" => "string"}},
        "amount_difference" => nullable_string_schema(),
        "days_apart" => %{"type" => "integer"},
        "amount" => nullable_string_schema(),
        "date" => %{"type" => ["string", "null"], "format" => "date"},
        "counterparty_name" => nullable_string_schema(),
        "counterparty_id" => nullable_uuid_schema()
      },
      "required" => [
        "object",
        "document_type",
        "document_id",
        "match_key",
        "confidence",
        "match_reasons"
      ]
    }
  end

  defp batch_result_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["batch_result"]},
        "data" => %{
          "type" => "object",
          "properties" => %{
            "processed" => %{"type" => "integer"},
            "succeeded" => %{"type" => "integer"},
            "failed" => %{"type" => "integer"},
            "results" => %{
              "type" => "array",
              "items" => %{
                "type" => "object",
                "properties" => %{
                  "id" => nullable_uuid_schema(),
                  "status" => %{"type" => "string", "enum" => ["success", "error"]},
                  "reason" => nullable_string_schema()
                },
                "required" => ["status"]
              }
            }
          },
          "required" => ["processed", "succeeded", "failed", "results"]
        }
      },
      "required" => ["object", "data"]
    }
  end

  defp debit_credit_totals_schema do
    %{
      "type" => "object",
      "properties" => %{
        "debits" => decimal_string_schema(),
        "credits" => decimal_string_schema(),
        "balanced" => %{"type" => "boolean"}
      }
    }
  end

  defp pagination_schema do
    %{
      "type" => "object",
      "properties" => %{
        "page" => %{"type" => "integer"},
        "limit" => %{"type" => "integer"},
        "total_count" => %{"type" => "integer"},
        "has_more" => %{"type" => "boolean"}
      },
      "required" => ["page", "limit", "total_count", "has_more"]
    }
  end

  defp offset_pagination_schema do
    %{
      "type" => "object",
      "properties" => %{
        "limit" => %{"type" => "integer"},
        "offset" => %{"type" => "integer"},
        "total_count" => %{"type" => "integer"},
        "has_more" => %{"type" => "boolean"}
      },
      "required" => ["limit", "offset", "total_count", "has_more"]
    }
  end

  defp uuid_schema, do: %{"type" => "string", "format" => "uuid"}
  defp nullable_uuid_schema, do: %{"type" => ["string", "null"], "format" => "uuid"}
  defp date_schema, do: %{"type" => "string", "format" => "date"}
  defp decimal_string_schema, do: %{"type" => "string", "description" => "Decimal string"}

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)

  defp invoice_input_schema do
    ensure_projection_modules!(CanonicalInvoiceContract, InvoiceProjections)

    schema =
      InvoiceProjections.create_input_schema()

    put_in(schema, ["properties", "memo"], %{
      "type" => "string",
      "description" => "Optional memo or notes"
    })
  end

  defp credit_memo_create_input_schema do
    ensure_projection_modules!(CanonicalCreditMemoContract, CreditMemoProjections)

    schema = CreditMemoProjections.create_input_schema()

    properties =
      schema
      |> Map.fetch!("properties")
      |> Map.delete("invoice_id")
      |> put_in(["status", "enum"], ["open"])
      |> update_in(["approval_status", "enum"], &List.delete(&1, "void"))

    schema
    |> Map.put("properties", properties)
    |> Map.update("required", [], &List.delete(&1, "invoice_id"))
  end

  defp credit_memo_update_input_schema do
    schema = credit_memo_create_input_schema()

    properties =
      schema
      |> Map.fetch!("properties")
      |> put_in(["status", "enum"], ["open", "partially_applied", "applied"])

    schema
    |> Map.put("properties", properties)
    |> Map.put("required", [])
  end

  defp projection_entry_opts(contract_module, projection_module, opts) do
    opts
    |> Keyword.put_new_lazy(:input_schema, fn ->
      create_input_schema(contract_module, projection_module)
    end)
    |> Keyword.put_new_lazy(:record_schema, fn ->
      record_schema(contract_module, projection_module)
    end)
  end

  defp create_input_schema(contract_module, projection_module) do
    ensure_projection_modules!(contract_module, projection_module)
    projection_module.create_input_schema()
  end

  defp record_schema(contract_module, projection_module) do
    ensure_projection_modules!(contract_module, projection_module)
    projection_module.api() |> Projection.json_schema!()
  end

  defp ensure_projection_modules!(contract_module, projection_module) do
    Code.ensure_compiled!(contract_module)
    Code.ensure_compiled!(projection_module)
  end

  defp account_index_response_schema do
    %{
      "type" => "object",
      "properties" => %{
        "object" => %{"type" => "string", "enum" => ["list"]},
        "data" => %{
          "type" => "array",
          "items" => account_runtime_record_schema(false)
        },
        "pagination" => %{
          "type" => "object",
          "properties" => %{
            "page" => %{"type" => "integer"},
            "limit" => %{"type" => "integer"}
          },
          "required" => ["page", "limit"]
        },
        "as_of_date" => %{"type" => "string", "format" => "date"}
      },
      "required" => ["object", "data", "pagination", "as_of_date"]
    }
  end

  defp account_show_response_schema do
    account_runtime_record_schema(true)
  end

  defp account_runtime_record_schema(include_description?) do
    data_properties =
      %{
        "code" => nullable_string_schema(),
        "name" => %{"type" => "string"},
        "account_type" => %{
          "type" => "string",
          "enum" => ["asset", "liability", "equity", "revenue", "expense"]
        },
        "is_active" => %{"type" => "boolean"},
        "normal_balance" => %{"type" => "string", "enum" => ["debit", "credit"]},
        "balance" => nullable_string_schema()
      }
      |> maybe_put_description(include_description?)

    %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string", "format" => "uuid"},
        "object" => %{"type" => "string", "enum" => ["account"]},
        "data" => %{
          "type" => "object",
          "properties" => data_properties,
          "required" => ["name", "account_type", "is_active", "normal_balance"]
        }
      },
      "required" => ["id", "object", "data"]
    }
  end

  defp maybe_put_description(properties, true) do
    Map.put(properties, "description", nullable_string_schema())
  end

  defp maybe_put_description(properties, false), do: properties

  defp nullable_string_schema do
    %{"type" => ["string", "null"]}
  end

  defp nullable_datetime_schema do
    %{"type" => ["string", "null"], "format" => "date-time"}
  end

  defp nullable_date_schema do
    %{"type" => ["string", "null"], "format" => "date"}
  end
end
