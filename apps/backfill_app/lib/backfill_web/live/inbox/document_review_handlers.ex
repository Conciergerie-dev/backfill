# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLive.DocumentReviewHandlers do
  @moduledoc """
  Event handlers for document review tasks in the inbox.

  All functions accept socket (and params where applicable) and
  return `{:noreply, socket}` — intended to be called from
  `InboxLive.handle_event/3` delegation clauses.
  """
  import Phoenix.LiveView, only: [put_flash: 3]
  import Phoenix.Component, only: [assign: 3]

  alias Backfill.Vat.{Accounts, Amounts, Lines}
  alias Backfill.DocumentExtractionEvidence
  alias Backfill.Documents.TransactionLinks
  alias Backfill.Domains.Banking
  alias Backfill.Domains.Inbox
  alias Backfill.Domains.Ledger
  alias Backfill.Finance.VendorBillAutoPost
  alias Backfill.Inbound.Finance.JournalEntryWorkflow
  alias Backfill.Inbox.DocumentApproval
  alias Backfill.Inbox.DocumentApproval.QontoMatch
  alias Backfill.Inbox.DocumentExtractionRetry
  alias Backfill.Provenance.ManualJournalSourceEvidence
  alias Backfill.Repo
  alias Backfill.Resources.Finance.Account
  alias Backfill.Resources.Upload
  alias BackfillWeb.Components.LineItemsColumns
  alias BackfillWeb.Components.LineItemsEditor
  alias BackfillWeb.Helpers.AccountOptions
  alias BackfillWeb.InboxLive.DocumentReview
  alias BackfillWeb.StorageDownloadController

  require Logger

  # ============================================================================
  # Init
  # ============================================================================

  @doc """
  Initialize socket assigns for a document_review task.
  Called from `maybe_load_categorization_data` when selecting a document_review task.
  """
  def init_document_state(socket, task) do
    tenant_id = socket.assigns.tenant.id
    metadata = task.metadata || %{}
    # Saved review corrections (e.g. from the assistant) override the extraction.
    draft = Map.get(metadata, DocumentExtractionEvidence.review_draft_key(), %{})

    # Load customers, items, and revenue accounts for invoice tasks
    {customers, items, selected_customer, document_form, revenue_account_options} =
      if metadata["document_type"] == "invoice" do
        invoice_review_data(socket, metadata, draft)
      else
        {[], [], nil, %{}, []}
      end

    # Normalize line items to the shape expected by LineItemsGrid and save paths.
    line_items =
      if metadata["document_type"] == "invoice" do
        DocumentReview.normalize_line_items(draft["line_items"] || metadata["line_items"])
      else
        []
      end

    # Load bank accounts for bank statement tasks
    {bank_accounts, selected_transaction_ids} =
      if metadata["document_type"] == "bank_statement" do
        bank_statement_review_data(tenant_id, metadata)
      else
        {[], MapSet.new()}
      end

    # Generate signed preview URL for the uploaded document
    preview_url =
      if metadata["upload_id"] do
        StorageDownloadController.upload_preview_url(
          metadata["upload_id"],
          socket.assigns.actor
        )
      end

    qonto_upload = load_qonto_upload(tenant_id, task.source_id || metadata["upload_id"])

    qonto_match =
      compute_qonto_match(socket.assigns.tenant, task, qonto_upload, document_form)

    document_form = default_qonto_receipt_form(metadata, qonto_match, document_form)

    socket
    |> assign(:document_form, document_form)
    |> assign(:qonto_upload, qonto_upload)
    |> assign(:qonto_match, qonto_match)
    |> assign_transaction_link(task, document_form)
    |> assign(:line_items, line_items)
    |> assign(:line_visible_columns, LineItemsColumns.default_visible(:invoice))
    |> assign(:line_column_picker_open, false)
    |> assign(:doc_review_bank_accounts, bank_accounts)
    |> assign(:selected_transaction_ids, selected_transaction_ids)
    |> assign(:selected_bank_account_id, nil)
    |> assign(:customers, customers)
    |> assign(:items, items)
    |> assign(:selected_customer, selected_customer)
    |> assign(:expense_accounts, expense_account_options(tenant_id, metadata))
    |> assign(:revenue_accounts, revenue_account_options)
    |> assign(:transfer_accounts, [])
    |> assign(:categorize_form, %{})
    |> assign(:document_preview_url, preview_url)
    |> assign(:document_preview_content_type, metadata["content_type"])
  end

  defp default_qonto_receipt_form(
         %{"document_type" => "receipt"},
         %{action: action},
         form
       )
       when action in [:link_pending, :vat_switch] do
    Map.put_new(form, "receipt_as", "vendor_bill")
  end

  defp default_qonto_receipt_form(_metadata, _qonto_match, form), do: form

  defp expense_account_options(tenant_id, %{"document_type" => type})
       when type in ["invoice", "receipt"] do
    case Ledger.list_accounts_by_type("expense", tenant: tenant_id) do
      {:ok, accounts} -> Enum.filter(accounts, & &1.active)
      _ -> []
    end
  end

  defp expense_account_options(_tenant_id, _metadata), do: []

  defp bank_statement_review_data(tenant_id, metadata) do
    accounts =
      case Banking.list_active_bank_accounts(tenant: tenant_id) do
        {:ok, accounts} -> accounts
        _ -> []
      end

    # Select all transactions by default
    txns = metadata["transactions"] || []

    all_ids =
      if txns != [], do: 0..(length(txns) - 1) |> Enum.into(MapSet.new()), else: MapSet.new()

    {accounts, all_ids}
  end

  defp invoice_review_data(socket, metadata, draft) do
    tenant_id = socket.assigns.tenant.id
    customers = load_customers(socket)
    items = load_items(socket)

    # Auto-match extracted customer name to existing customer
    extracted_name = metadata["customer_name"] || metadata["vendor_name"]
    {matched_customer, customer_id} = find_matching_customer(customers, extracted_name)

    matched_customer =
      if draft["customer_id"],
        do: Enum.find(customers, &(&1.id == draft["customer_id"])),
        else: matched_customer

    form = if customer_id, do: %{"customer_id" => customer_id}, else: %{}
    form = Map.merge(form, Map.delete(draft, "line_items"))

    # Load revenue accounts for line item account dropdown.
    rev_accounts =
      case Ledger.list_accounts_by_type("revenue", tenant: tenant_id) do
        {:ok, accounts} ->
          accounts
          |> Enum.filter(& &1.active)
          |> AccountOptions.hierarchical_account_options()

        _ ->
          []
      end

    {customers, items, matched_customer, form, rev_accounts}
  end

  @doc """
  Reloads the open review after saved corrections to `task_id`, keeping the
  reviewer's unsaved edits to fields the correction did not change.
  """
  def handle_task_updated(task_id, fields, socket) do
    %{document_form: local_form, line_visible_columns: columns} = socket.assigns

    with true <-
           socket.assigns.detail_source == :inbox_task and socket.assigns.selected_id == task_id,
         {:ok, task} <-
           Inbox.get_task(task_id,
             tenant: socket.assigns.tenant.id,
             actor: socket.assigns[:actor]
           ) do
      socket = socket |> assign(:detail, task) |> init_document_state(task)
      form = Map.merge(socket.assigns.document_form, Map.drop(local_form, fields))

      {:noreply,
       socket
       |> assign(:document_form, form)
       |> assign(:line_items, form["line_items"] || socket.assigns.line_items)
       |> assign(
         :selected_customer,
         Enum.find(socket.assigns.customers, &(&1.id == form["customer_id"]))
       )
       |> assign(:line_visible_columns, columns)
       |> put_flash(:info, "The assistant updated this invoice review.")}
    else
      _ -> {:noreply, socket}
    end
  end

  # ============================================================================
  # Form Change
  # ============================================================================

  def handle_form_change(params, socket) do
    # Handle line item params from LineItemsGrid.
    lines_params = params["lines"]

    document_form =
      socket.assigns.document_form
      |> Map.merge(Map.drop(params, ["_target", "action", "task_id", "selected_txns", "lines"]))

    # Merge line item edits into the document form
    document_form =
      if lines_params && is_map(lines_params) do
        updated =
          lines_params
          |> LineItemsEditor.parse_lines()
          |> LineItemsEditor.auto_calculate_amounts(params["_target"])

        Map.put(document_form, "line_items", updated)
      else
        document_form
      end

    document_form = sync_receipt_form_target(document_form, params)

    socket = assign(socket, :document_form, document_form)

    # Sync line_items assign for LiveView
    socket =
      if document_form["line_items"] do
        assign(socket, :line_items, document_form["line_items"])
      else
        socket
      end

    # Handle bank account selection for bank statements
    socket =
      if bank_account_id = params["bank_account_id"] do
        assign(socket, :selected_bank_account_id, bank_account_id)
      else
        socket
      end

    {:noreply, refresh_qonto_match(socket, auto_switch?: params["_target"] != ["receipt_as"])}
  end

  defp sync_receipt_form_target(form, %{"_target" => ["receipt_as"], "receipt_as" => "expense"}),
    do: Map.delete(form, "vat_allocation")

  defp sync_receipt_form_target(form, %{"_target" => ["vat_allocation"]}),
    do: Map.put(form, "receipt_as", "vendor_bill")

  defp sync_receipt_form_target(form, _params), do: form

  # ============================================================================
  # Line Item Handlers
  # ============================================================================

  def handle_add_line(socket) do
    line_items = socket.assigns.line_items
    updated = line_items ++ [LineItemsEditor.initial_line_item()]

    document_form = Map.put(socket.assigns.document_form, "line_items", updated)

    {:noreply,
     socket
     |> assign(:line_items, updated)
     |> assign(:document_form, document_form)}
  end

  def handle_remove_line(%{"index" => idx_str}, socket) do
    idx = String.to_integer(idx_str)
    line_items = socket.assigns.line_items
    updated = List.delete_at(line_items, idx)

    # Ensure at least one line remains
    updated = if updated == [], do: [LineItemsEditor.initial_line_item()], else: updated

    document_form = Map.put(socket.assigns.document_form, "line_items", updated)

    {:noreply,
     socket
     |> assign(:line_items, updated)
     |> assign(:document_form, document_form)}
  end

  def handle_toggle_line_column(%{"key" => key}, socket) do
    visible =
      LineItemsColumns.toggle_visible(socket.assigns.line_visible_columns, key, :invoice)

    {:noreply, assign(socket, :line_visible_columns, visible)}
  end

  def handle_toggle_line_column_picker(socket) do
    {:noreply, assign(socket, :line_column_picker_open, !socket.assigns.line_column_picker_open)}
  end

  def handle_close_line_column_picker(socket) do
    {:noreply, assign(socket, :line_column_picker_open, false)}
  end

  def handle_line_item_selected(%{"index" => index_str, "item_id" => item_id}, socket) do
    index = String.to_integer(index_str)

    item =
      if item_id in [nil, ""] do
        nil
      else
        Enum.find(socket.assigns.items, fn item ->
          to_string(Map.get(item, :id) || Map.get(item, "id")) == item_id
        end)
      end

    line_items =
      case {item_id, item} do
        {blank, _} when blank in [nil, ""] ->
          List.update_at(socket.assigns.line_items, index, fn line ->
            line
            |> Map.put("item_id", nil)
            |> Map.put("account_id", nil)
          end)

        {_, nil} ->
          socket.assigns.line_items

        {_, item} ->
          socket.assigns.line_items
          |> List.update_at(index, fn line -> apply_item_to_line(line, item) end)
          |> LineItemsEditor.ensure_trailing_empty_line()
      end

    document_form = Map.put(socket.assigns.document_form, "line_items", line_items)

    {:noreply,
     socket
     |> assign(:line_items, line_items)
     |> assign(:document_form, document_form)}
  end

  # ============================================================================
  # Bank Statement Transaction Selection
  # ============================================================================

  def handle_toggle_stmt_txn(%{"idx" => idx_str}, socket) do
    idx = String.to_integer(idx_str)
    selected = socket.assigns.selected_transaction_ids

    selected =
      if MapSet.member?(selected, idx) do
        MapSet.delete(selected, idx)
      else
        MapSet.put(selected, idx)
      end

    {:noreply, assign(socket, :selected_transaction_ids, selected)}
  end

  def handle_select_all_stmt_txns(socket) do
    transactions = (socket.assigns.detail && socket.assigns.detail.metadata["transactions"]) || []
    all_ids = 0..(length(transactions) - 1) |> Enum.into(MapSet.new())
    {:noreply, assign(socket, :selected_transaction_ids, all_ids)}
  end

  def handle_deselect_all_stmt_txns(socket) do
    {:noreply, assign(socket, :selected_transaction_ids, MapSet.new())}
  end

  # ============================================================================
  # Retry Extraction
  # ============================================================================

  def handle_retry_extraction(_params, socket) do
    task_id = socket.assigns.detail && socket.assigns.detail.id

    case DocumentExtractionRetry.enqueue(
           socket.assigns.tenant,
           task_id,
           socket.assigns[:actor]
         ) do
      {:ok, _job} ->
        {:noreply,
         socket
         |> put_flash(:info, "Retrying document extraction...")
         |> load_tasks_and_clear()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, retry_error(reason))}
    end
  end

  @doc "Fork: reads every selected document still under review again; other items are skipped."
  def handle_bulk_read_again(socket) do
    %{tenant: tenant, selected_ids: selected_ids} = socket.assigns

    results =
      Enum.map(selected_ids, &DocumentExtractionRetry.enqueue(tenant, &1, socket.assigns[:actor]))

    blocked = Enum.find([:forbidden, :not_configured], &({:error, &1} in results))
    read = Enum.count(results, &match?({:ok, _job}, &1))

    if blocked do
      {:noreply, put_flash(socket, :error, retry_error(blocked))}
    else
      {:noreply,
       socket
       |> put_flash(
         if(read > 0, do: :info, else: :error),
         read_again_message(read, length(results) - read)
       )
       |> assign(:selected_ids, MapSet.new())
       |> assign(:selected_retry_blocked_ids, MapSet.new())
       |> load_tasks_and_clear()}
    end
  end

  defp retry_error(:forbidden), do: "Your current role cannot retry document extraction"

  defp retry_error(:not_configured),
    do: "Document scanning is unavailable because the AI provider is not configured."

  defp retry_error(_reason), do: "Unable to retry document extraction for this task"

  defp read_again_message(0, _skipped), do: "No document to read again in this selection"
  defp read_again_message(read, 0), do: "Reading #{count(read, "document")} again"

  defp read_again_message(read, skipped),
    do: "#{read_again_message(read, 0)}; #{count(skipped, "item")} skipped"

  defp count(1, noun), do: "1 #{noun}"
  defp count(number, noun), do: "#{number} #{noun}s"

  # ============================================================================
  # Approval Handlers
  # ============================================================================

  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def handle_approve(%{"action" => "create_invoice"} = params, socket) do
    actor = socket.assigns.actor
    task = socket.assigns.detail
    metadata = task.metadata
    doc_form = socket.assigns.document_form

    # Parse line items from form submit params (like invoice_form_live does),
    # falling back to socket assigns or metadata
    raw_lines =
      if is_map(params["lines"]) do
        LineItemsEditor.parse_lines(params["lines"])
      else
        socket.assigns.line_items
        |> case do
          [] -> metadata["line_items"] || []
          items -> items
        end
      end

    lines =
      raw_lines
      |> LineItemsEditor.strip_empty_lines()
      |> Enum.with_index(1)
      |> Enum.map(fn {item, index} ->
        rate = item["rate"] || item["unit_price"]

        # Calculate amount from qty * rate when amount is empty (LineItemsEditor
        # auto-calculates at display time but doesn't persist back to the map)
        amount =
          case item["amount"] do
            nil -> line_amount_string(item)
            "" -> line_amount_string(item)
            amt -> amt
          end

        %{
          "line_type" => "line_item",
          "line_key" => presence(item["line_key"]) || "document-review-line-#{index}",
          "description" => presence(item["description"]) || "Line item",
          "amount" => amount || "0",
          "quantity" => item["quantity"],
          "unit_price" => rate,
          "item_id" => item["item_id"],
          "account_id" => item["account_id"]
        }
      end)

    # Ensure at least one line item
    lines =
      if lines == [] do
        [
          %{
            "line_type" => "line_item",
            "line_key" => "document-review-line-1",
            "description" => "Total",
            "amount" => to_string(params["total_amount"] || metadata["total_amount"] || 0)
          }
        ]
      else
        lines
      end

    # Resolve customer: prefer selected customer, fall back to extracted name
    selected_customer = socket.assigns.selected_customer

    {customer_id, customer_name} =
      if selected_customer do
        {selected_customer.id, selected_customer.name}
      else
        {doc_form["customer_id"] || params["customer_id"],
         params["customer_name"] || doc_form["customer_name"] ||
           metadata["customer_name"] || metadata["vendor_name"]}
      end

    # The invoice total is the reviewed lines' total — the figure the Draft
    # totals panel shows — so edited lines change the total and the AR debit
    # balances the revenue lines instead of keeping the extracted total.
    computed_total =
      lines
      |> Enum.reduce(Decimal.new(0), fn line, acc ->
        case Decimal.cast(line["amount"]) do
          {:ok, d} -> Decimal.add(acc, d)
          _ -> acc
        end
      end)
      |> Decimal.to_string()

    payload = %{
      "document_number" => params["invoice_number"] || metadata["invoice_number"],
      "currency" => params["currency"] || metadata["currency"],
      "total_amount" => computed_total,
      "status" => "open",
      "customer_id" => customer_id,
      "customer_name" => customer_name,
      "terms" => params["terms"],
      "issued_at" => parse_date_to_datetime(params["invoice_date"] || metadata["invoice_date"]),
      "due_at" => parse_date_to_datetime(params["due_date"] || metadata["due_date"]),
      "lines" => lines,
      "metadata" => %{
        "upload_id" => metadata["upload_id"],
        "filename" => metadata["filename"],
        "notes" => params["notes"]
      }
    }

    if Enum.all?(lines, &match?({:ok, _uuid}, Ecto.UUID.cast(&1["account_id"]))) do
      case approve_document(task, params, :invoice, payload, actor, socket) do
        {:ok, _result} ->
          {:noreply,
           socket
           |> put_flash(:success, "Invoice created successfully")
           |> load_tasks_and_advance()}

        {:error, {:invalid_payload, errors}} ->
          msg = format_validation_errors(errors)
          {:noreply, put_flash(socket, :error, "Invalid invoice data: #{msg}")}

        {:error, {:processing_failed, %{detail: detail}}} ->
          {:noreply, put_flash(socket, :error, "Failed to create invoice: #{inspect(detail)}")}

        {:error, reason} ->
          {:noreply,
           put_flash(
             socket,
             :error,
             "Failed to create invoice. #{approval_error_message(reason)}"
           )}
      end
    else
      {:noreply,
       put_flash(socket, :error, "Select an account for every invoice line before approval")}
    end
  end

  def handle_approve(%{"action" => "create_expense"} = params, socket) do
    cond do
      attachment_only_qonto?(socket) ->
        approve_qonto_expense_attachment(params, socket)

      vat_switch_qonto?(socket) ->
        handle_approve(
          params
          |> Map.put("action", "create_receipt_bill")
          |> Map.put_new("expense_account_id", socket.assigns.document_form["expense_account_id"])
          |> Map.put_new("vat_allocation", socket.assigns.document_form["vat_allocation"]),
          socket
        )

      true ->
        handle_standard_expense_approve(params, socket)
    end
  end

  def handle_approve(%{"action" => "create_vendor_bill"} = params, socket) do
    metadata = socket.assigns.detail.metadata || %{}
    bill_date = review_value(params, metadata, "invoice_date")
    vendor_name = review_value(params, metadata, "vendor_name")
    currency = resolved_currency(params, metadata, socket.assigns.tenant)

    payload =
      %{
        "vendor_name" => vendor_name,
        "document_number" => review_value(params, metadata, "invoice_number"),
        "currency" => currency,
        "total_amount" => review_value(params, metadata, "total_amount"),
        "bill_date" => bill_date,
        "due_date" => presence(params["due_date"]) || metadata["due_date"]
      }
      |> Map.merge(vat_payload(params, metadata, "total_amount", vendor_name, currency))

    approve_and_report(socket, params, :vendor_bill, payload, "Bill")
  end

  def handle_approve(%{"action" => "create_receipt_bill"} = params, socket) do
    metadata = socket.assigns.detail.metadata || %{}
    vendor_name = review_value(params, metadata, "merchant_name")
    currency = resolved_currency(params, metadata, socket.assigns.tenant)

    payload =
      %{
        "vendor_name" => vendor_name,
        "currency" => currency,
        "total_amount" => review_value(params, metadata, "receipt_total"),
        "bill_date" => review_value(params, metadata, "receipt_date")
      }
      |> Map.merge(vat_payload(params, metadata, "receipt_total", vendor_name, currency))

    approve_and_report(socket, params, :vendor_bill, payload, "Bill")
  end

  def handle_approve(%{"action" => "create_quote"} = params, socket) do
    metadata = socket.assigns.detail.metadata || %{}
    total = review_value(params, metadata, "total_amount")

    payload = %{
      "customer_name" => review_value(params, metadata, "customer_name"),
      "document_number" => review_value(params, metadata, "quote_number"),
      "currency" => review_value(params, metadata, "currency"),
      "total_amount" => total,
      "issued_at" => presence(params["quote_date"]) || metadata["quote_date"],
      "expires_at" => presence(params["expiry_date"]) || metadata["expiry_date"],
      "lines" => [
        %{
          "line_key" => "document-review-line-1",
          "description" => "Quote total",
          "amount" => total
        }
      ]
    }

    approve_and_report(socket, params, :quote, payload, "Quote")
  end

  def handle_approve(%{"action" => "import_transactions"} = params, socket) do
    tenant = socket.assigns.tenant
    user_id = socket.assigns.current_user.id
    actor = socket.assigns[:actor]
    task = socket.assigns.detail
    metadata = task.metadata
    selected_ids = socket.assigns.selected_transaction_ids
    bank_account_id = params["bank_account_id"] || socket.assigns.selected_bank_account_id

    if bank_account_id == nil or bank_account_id == "" do
      {:noreply, put_flash(socket, :error, "Please select a bank account first")}
    else
      all_transactions = metadata["transactions"] || []

      selected_transactions =
        all_transactions
        |> Enum.with_index()
        |> Enum.filter(fn {_txn, idx} -> MapSet.member?(selected_ids, idx) end)

      if selected_transactions == [] do
        {:noreply, put_flash(socket, :error, "Please select at least one transaction to import")}
      else
        with {:ok, bank_account} <-
               Banking.get_bank_account(bank_account_id, tenant: tenant.id, actor: actor),
             true <- not is_nil(bank_account.gl_account_id),
             {:ok, expense_account} <- account_for_slot("expense", tenant, actor),
             {:ok, revenue_account} <- account_for_slot("revenue", tenant, actor) do
          results =
            Enum.map(selected_transactions, fn {txn, index} ->
              create_journal_entry_from_statement_txn(
                txn,
                index,
                task,
                bank_account.gl_account_id,
                expense_account,
                revenue_account,
                tenant,
                actor
              )
            end)

          success_count = Enum.count(results, &match?({:ok, _}, &1))
          error_count = Enum.count(results, &match?({:error, _}, &1))

          if success_count > 0 do
            notes = "Imported #{success_count} transactions from bank statement"

            Inbox.resolve_task(
              task,
              %{
                resolved_by_id: user_id,
                resolution_notes: notes
              },
              tenant: tenant.id,
              actor: actor
            )

            message =
              if error_count > 0 do
                "Imported #{success_count} transactions (#{error_count} failed)"
              else
                "Imported #{success_count} transactions"
              end

            {:noreply,
             socket
             |> put_flash(:success, message)
             |> load_tasks_and_advance()}
          else
            {:noreply, put_flash(socket, :error, "Failed to import transactions")}
          end
        else
          false ->
            {:noreply,
             put_flash(socket, :error, "Selected bank account has no GL account mapped")}

          {:error, {:missing_slot, slot}} ->
            {:noreply, put_flash(socket, :error, "No active account assigned to #{slot} slot")}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Failed to import transactions")}
        end
      end
    end
  end

  defp resolved_currency(params, metadata, tenant) do
    presence(Map.get(params, "currency")) ||
      presence(Map.get(metadata, "currency")) ||
      presence(Map.get(tenant, :functional_currency)) ||
      "EUR"
  end

  # Fork: charge lines at HT and one tax line per rate, from the reviewer's VAT fields.
  defp vat_payload(params, metadata, total_key, vendor_name, currency) do
    form = DocumentReview.vat_form(metadata, params, total_key)

    vat =
      form
      |> Amounts.from_form("invoice")
      |> Lines.build(currency, vendor_name || "Supplier bill")

    account_id = presence(params["expense_account_id"])

    lines =
      vat.lines
      |> Enum.with_index(1)
      |> Enum.map(fn {line, n} ->
        line = Map.put(line, "line_key", "document-review-line-#{n}")
        if line["line_type"] == "tax", do: line, else: Map.put(line, "account_id", account_id)
      end)

    allocation =
      if params["vat_allocation"] in ~w(taxed exempt shared),
        do: params["vat_allocation"],
        else: "shared"

    %{
      "subtotal" => vat.subtotal,
      "tax_amount" => vat.tax_amount,
      "lines" => lines,
      "metadata" => Map.put(vat.metadata, "vat_allocation", allocation)
    }
  end

  # Until the reviewer edits them, the rates are the extracted ones.
  defp current_vat_rates(socket) do
    socket.assigns.document_form["vat_rates"] ||
      DocumentReview.vat_form(
        get_in(socket.assigns, [:detail, Access.key(:metadata)]),
        %{},
        "total_amount"
      )["vat_rates"]
  end

  def handle_add_vat_rate(socket) do
    rates = current_vat_rates(socket)
    next = rates |> Map.keys() |> Enum.map(&String.to_integer/1) |> Enum.max(fn -> -1 end)
    rates = Map.put(rates, Integer.to_string(next + 1), %{})

    socket =
      socket
      |> assign(:document_form, Map.put(socket.assigns.document_form, "vat_rates", rates))
      |> refresh_qonto_match()

    {:noreply, socket}
  end

  def handle_remove_vat_rate(%{"index" => index}, socket) do
    rates = Map.delete(current_vat_rates(socket), index)

    socket =
      socket
      |> assign(:document_form, Map.put(socket.assigns.document_form, "vat_rates", rates))
      |> refresh_qonto_match()

    {:noreply, socket}
  end

  # ============================================================================
  # Private Helpers
  # ============================================================================

  defp approve_expense({:ok, task, payload, actor}, params, socket) do
    unless qonto_handles_vat_account?(socket) do
      Accounts.ensure_for_purchase(socket.assigns.tenant, actor, payload["lines"] || [])
    end

    case approve_document(task, params, :expense, payload, actor, socket) do
      {:ok, result} ->
        {:noreply,
         socket
         |> put_flash(:success, qonto_success_message(result, "Expense"))
         |> load_tasks_and_advance()}

      {:error, reason} ->
        {:noreply,
         socket
         |> refresh_qonto_match()
         |> put_flash(:error, "Failed to create expense. #{approval_error_message(reason)}")}
    end
  end

  defp approve_and_report(socket, params, kind, payload, label) do
    # Fork: before the approval transaction, where Ash notifications (audit) would be lost.
    # Skip when Qonto handles the attachment or manages 44566 after VAT-switch preflight.
    if kind == :vendor_bill and not qonto_handles_vat_account?(socket) do
      Accounts.ensure_for_purchase(
        socket.assigns.tenant,
        socket.assigns.actor,
        payload["lines"] || []
      )
    end

    case approve_document(
           socket.assigns.detail,
           params,
           kind,
           payload,
           socket.assigns.actor,
           socket
         ) do
      {:ok, result} ->
        {:noreply,
         socket
         |> put_flash(:success, qonto_success_message(result, label))
         |> load_tasks_and_advance()}

      {:error, :document_approval_party_required} ->
        {:noreply,
         socket
         |> refresh_qonto_match()
         |> put_flash(:error, "Enter the vendor or customer name.")}

      {:error, reason} ->
        {:noreply,
         socket
         |> refresh_qonto_match()
         |> put_flash(
           :error,
           "Failed to create #{String.downcase(label)}. #{approval_error_message(reason)}"
         )}
    end
  end

  defp qonto_success_message(%{qonto_action: :attached_expense}, _label),
    do: "Document attached to existing expense"

  defp qonto_success_message(%{qonto_action: :attached_bill}, _label),
    do: "Document attached to existing supplier bill"

  defp qonto_success_message(%{qonto_action: :vat_switched}, _label),
    do: "Expense replaced with supplier bill and VAT"

  defp qonto_success_message(%{qonto_action: :linked_pending}, _label),
    do: "Bill created and matched to pending bank transaction"

  defp qonto_success_message(_result, label), do: "#{label} created successfully"

  defp attachment_only_qonto?(socket) do
    match?(
      %{action: action} when action in [:attach_expense, :attach_bill],
      socket.assigns[:qonto_match]
    )
  end

  defp qonto_handles_vat_account?(socket) do
    match?(
      %{action: action}
      when action in [:attach_expense, :attach_bill, :vat_switch, :vat_deduction_unset],
      socket.assigns[:qonto_match]
    )
  end

  defp handle_standard_expense_approve(params, socket) do
    case prepare_expense_approval(params, socket) do
      {:ok, _task, _payload, _actor} = ready ->
        approve_expense(ready, params, socket)

      {:error, :vat_deduction_unset} ->
        {:noreply,
         socket
         |> refresh_qonto_match()
         |> put_flash(:error, VendorBillAutoPost.error_message(:vat_deduction_unset))}

      {:error, reason} ->
        {:noreply,
         socket
         |> refresh_qonto_match()
         |> put_flash(:error, "Required expense account is unavailable: #{inspect(reason)}")}
    end
  end

  defp approve_qonto_expense_attachment(params, socket) do
    task = socket.assigns.detail
    metadata = task.metadata || %{}
    tenant = socket.assigns.tenant
    actor = socket.assigns.actor
    amount = review_value(params, metadata, "receipt_total")
    merchant = review_value(params, metadata, "merchant_name")

    currency = resolved_currency(params, metadata, tenant)

    payload =
      %{
        "amount" => amount,
        "total_amount" => amount,
        "currency" => currency
      }
      |> Map.merge(vat_payload(params, metadata, "receipt_total", merchant, currency))

    case approve_document(task, params, :expense, payload, actor, socket) do
      {:ok, result} ->
        {:noreply,
         socket
         |> put_flash(:success, qonto_success_message(result, "Expense"))
         |> load_tasks_and_advance()}

      {:error, reason} ->
        {:noreply,
         socket
         |> refresh_qonto_match()
         |> put_flash(:error, "Failed to attach document. #{approval_error_message(reason)}")}
    end
  end

  defp load_qonto_upload(tenant_id, upload_id) when is_binary(upload_id) do
    case Ecto.UUID.cast(upload_id) do
      {:ok, uuid} ->
        Repo.with_tenant(tenant_id, fn ->
          Repo.get_by(Upload, id: uuid, tenant_id: tenant_id)
        end)

      :error ->
        nil
    end
  end

  defp load_qonto_upload(_tenant_id, _upload_id), do: nil

  defp refresh_qonto_match(socket, opts \\ []) do
    case {socket.assigns[:detail], socket.assigns[:qonto_upload]} do
      {%{task_type: :document_review} = task, %Upload{} = upload} ->
        prev_match = socket.assigns[:qonto_match]
        form = socket.assigns.document_form
        match = compute_qonto_match(socket.assigns.tenant, task, upload, form)

        apply_refreshed_qonto_match(
          socket,
          task,
          upload,
          form,
          prev_match,
          match,
          Keyword.get(opts, :auto_switch?, true)
        )

      _other ->
        socket
    end
  end

  defp apply_refreshed_qonto_match(socket, task, upload, form, prev_match, match, auto_switch?) do
    if auto_switch? and switch_receipt_to_vendor_bill?(task.metadata, prev_match, match, form) do
      updated_form = Map.put(form, "receipt_as", "vendor_bill")
      updated_match = compute_qonto_match(socket.assigns.tenant, task, upload, updated_form)

      socket
      |> assign(:document_form, updated_form)
      |> assign(:qonto_match, updated_match)
      |> assign_transaction_link(task, updated_form)
    else
      socket
      |> assign(:qonto_match, match)
      |> assign_transaction_link(task, form)
    end
  end

  # What the review shows when approval would not reconcile the document with a transaction.
  defp assign_transaction_link(socket, task, form) do
    %{tenant: tenant, qonto_upload: upload, qonto_match: match} = socket.assigns

    link =
      with nil <- match,
           {total, currency, date} <- purchase(task, tenant, form) do
        case TransactionLinks.transaction(tenant.id, upload) do
          nil ->
            %{
              mismatch: nil,
              candidates: TransactionLinks.candidates(tenant.id, upload, total, currency, date)
            }

          transaction ->
            %{mismatch: transaction, candidates: []}
        end
      else
        _matched_or_not_a_purchase -> %{mismatch: nil, candidates: []}
      end

    assign(
      socket,
      :transaction_link,
      Map.put(link, :by_hand?, TransactionLinks.by_hand?(upload))
    )
  end

  defp purchase(task, tenant, form) do
    metadata = task.metadata || %{}

    keys =
      case metadata["document_type"] do
        "invoice" ->
          if DocumentReview.direction(task, tenant, form) == :purchase,
            do: {"total_amount", "invoice_date"}

        "receipt" ->
          {"receipt_total", "receipt_date"}

        _other ->
          nil
      end

    with {total_key, date_key} <- keys do
      {form[total_key] || metadata[total_key], resolved_currency(form, metadata, tenant),
       parsed_date(form[date_key] || metadata[date_key])}
    end
  end

  defp parsed_date(value) do
    case Date.from_iso8601(to_string(value)) do
      {:ok, date} -> date
      {:error, _reason} -> nil
    end
  end

  def handle_link_transaction(%{"id" => transaction_id}, socket) do
    %{tenant: tenant, detail: task, document_form: form, qonto_upload: upload} = socket.assigns

    with true <- Enum.any?(socket.assigns.transaction_link.candidates, &(&1.id == transaction_id)),
         {total, currency, _date} <- purchase(task, tenant, form),
         {:ok, upload} <-
           TransactionLinks.link(
             tenant.id,
             upload,
             transaction_id,
             total,
             currency,
             socket.assigns[:actor]
           ) do
      {:noreply, socket |> assign(:qonto_upload, upload) |> refresh_qonto_match()}
    else
      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "You cannot link documents in this company")}

      _changed ->
        {:noreply,
         socket
         |> put_flash(:error, "This transaction can no longer be linked to the document")
         |> refresh_qonto_match()}
    end
  end

  def handle_unlink_transaction(socket) do
    %{tenant: tenant, qonto_upload: upload} = socket.assigns

    case TransactionLinks.unlink(tenant.id, upload, socket.assigns[:actor]) do
      {:ok, upload} ->
        {:noreply, socket |> assign(:qonto_upload, upload) |> refresh_qonto_match()}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "This document cannot be unlinked")}
    end
  end

  defp switch_receipt_to_vendor_bill?(
         %{"document_type" => "receipt"},
         prev_match,
         %{action: action},
         form
       )
       when action in [:link_pending, :vat_switch] do
    not bill_qonto_match?(prev_match) and DocumentReview.receipt_as(form) == :expense
  end

  defp switch_receipt_to_vendor_bill?(_metadata, _prev_match, _match, _form), do: false

  defp bill_qonto_match?(%{action: action}) when action in [:link_pending, :vat_switch], do: true
  defp bill_qonto_match?(_other), do: false

  defp vat_switch_qonto?(socket),
    do: match?(%{action: :vat_switch}, socket.assigns[:qonto_match])

  defp compute_qonto_match(_tenant, _task, nil, _document_form), do: nil

  defp compute_qonto_match(tenant, task, upload, document_form) do
    metadata = task.metadata || %{}
    doc_type = metadata["document_type"]

    cond do
      doc_type == "invoice" and DocumentReview.direction(task, tenant, document_form) == :purchase ->
        preview_qonto(tenant, upload, metadata, document_form, "total_amount", "invoice")

      doc_type == "receipt" ->
        preview_qonto(tenant, upload, metadata, document_form, "receipt_total", "receipt")

      true ->
        nil
    end
  end

  defp preview_qonto(tenant, upload, metadata, document_form, total_key, doc_type) do
    total = document_form[total_key] || metadata[total_key]

    currency = resolved_currency(document_form, metadata, tenant)

    vat_form = DocumentReview.vat_form(metadata, document_form, total_key)
    vat = vat_form |> Amounts.from_form("invoice") |> Lines.build(currency, "Purchase")

    allocation =
      if doc_type == "receipt" and DocumentReview.receipt_as(document_form) == :expense,
        do: "shared",
        else: vat_form["vat_allocation"] || "shared"

    QontoMatch.preview(tenant, upload, total, currency, vat.lines, allocation, vat.tax_amount)
  end

  defp prepare_expense_approval(params, socket) do
    tenant = socket.assigns.tenant
    actor = socket.assigns.actor
    metadata = socket.assigns.detail.metadata || %{}
    merchant = review_value(params, metadata, "merchant_name")
    currency = resolved_currency(%{}, metadata, tenant)
    vat = vat_payload(params, metadata, "receipt_total", merchant || "Receipt total", currency)
    payment_method = review_value(params, metadata, "payment_method")
    payment_slot = if payment_method in ["credit", "credit_card"], do: "credit_card", else: "cash"

    with :ok <- check_expense_vat_deduction(tenant, vat),
         {:ok, %Account{} = expense_account} <- account_for_slot("expense", tenant, actor),
         {:ok, %Account{} = payment_account} <- account_for_slot(payment_slot, tenant, actor) do
      payload =
        expense_review_payload(
          params,
          metadata,
          payment_method,
          expense_account,
          payment_account,
          currency
        )
        |> merge_expense_vat(vat, expense_account)

      {:ok, socket.assigns.detail, payload, actor}
    end
  end

  defp check_expense_vat_deduction(tenant, vat) do
    if Accounts.deduction_missing?(tenant, vat["lines"] || []),
      do: {:error, :vat_deduction_unset},
      else: :ok
  end

  defp expense_review_payload(
         params,
         metadata,
         payment_method,
         expense_account,
         payment_account,
         currency
       ) do
    amount = review_value(params, metadata, "receipt_total")
    merchant = review_value(params, metadata, "merchant_name")
    description = merchant || "Expense from receipt"

    %{
      "amount" => amount,
      "total_amount" => amount,
      # Fork: a receipt without a printed currency is in the company's currency, not USD.
      "currency" => currency,
      "vendor_id" => presence(params["vendor_id"]),
      "vendor_name" => merchant,
      "category" => review_value(params, metadata, "category"),
      "description" => description,
      "expense_date" => review_value(params, metadata, "receipt_date"),
      "payment_method" => payment_method,
      "expense_account_id" => expense_account.id,
      "payment_account_id" => payment_account.id,
      "metadata" => %{
        "upload_id" => metadata["upload_id"],
        "filename" => metadata["filename"]
      }
    }
  end

  # Fork: HT charge lines and one tax line per rate (an expense has no subtotal field);
  # an expense's VAT allocation is always shared.
  defp merge_expense_vat(payload, vat, expense_account) do
    lines =
      Enum.map(vat["lines"], fn line ->
        {account_id, line} = Map.pop(line, "account_id")

        if line["line_type"] == "tax",
          do: line,
          else: Map.put(line, "expense_account_id", account_id || expense_account.id)
      end)

    payload
    |> Map.merge(%{"tax_amount" => vat["tax_amount"], "lines" => lines})
    |> Map.update!("metadata", &Map.merge(&1, Map.drop(vat["metadata"], ["vat_allocation"])))
  end

  defp review_value(params, metadata, key, default \\ nil) do
    Map.get(params, key) || Map.get(metadata, key) || default
  end

  # Delegate task loading and navigation back to the LiveView module.
  # We send messages to trigger these since we can't call
  # private functions in the LiveView module directly.
  defp load_tasks_and_advance(socket) do
    send(self(), :reload_and_advance)
    socket
  end

  defp load_tasks_and_clear(socket) do
    send(self(), :reload_and_clear)
    socket
  end

  defp approve_document(task, params, kind, payload, actor, socket) do
    if params["task_id"] == task.id do
      DocumentApproval.approve(
        socket.assigns.tenant,
        task.id,
        kind,
        payload,
        actor,
        %{
          request_id: socket.assigns[:inbox_request_id],
          session_digest: socket.assigns[:inbox_session_digest]
        }
      )
    else
      {:error, :document_approval_task_changed}
    end
  end

  defp approval_error_message(reason)
       when reason in [
              :document_approval_evidence_changed,
              :document_approval_authority_missing,
              :document_approval_kind_changed,
              :invalid_evidence
            ] do
    "The extracted data for this document could not be verified. " <>
      "Dismiss this task and upload the document again."
  end

  defp approval_error_message(reason)
       when reason in [:document_approval_file_changed, :document_approval_file_unavailable] do
    "The original document file is missing or has changed. Upload the document again."
  end

  defp approval_error_message(reason)
       when reason in [
              :document_approval_task_terminal,
              :document_approval_task_changed,
              :document_approval_target_changed
            ] do
    "This task was already completed or changed elsewhere. Refresh the inbox and try again."
  end

  defp approval_error_message(reason)
       when reason in [:document_approval_account_id_required, :document_approval_account_changed] do
    "Every line needs an active account. Choose a product/service or account for each line."
  end

  defp approval_error_message(reason)
       when reason in [:document_approval_reference_invalid, :document_approval_reference_changed] do
    "The selected customer or vendor could not be found or matches more than one record. " <>
      "Select it again."
  end

  defp approval_error_message(reason)
       when reason in [
              :document_approval_invoice_lines_required,
              :document_approval_expense_lines_required,
              :document_approval_vendor_bill_lines_required,
              :document_approval_quote_lines_required
            ] do
    "Add at least one line item."
  end

  defp approval_error_message(reason)
       when reason in [
              :document_approval_actor_unauthorized,
              :document_approval_actor_changed,
              :document_approval_request_invalid
            ] do
    "Your session could not be verified. Refresh the page and try again."
  end

  defp approval_error_message(reason)
       when reason in [
              :vat_deduction_unset,
              :vendor_bill_approval_required,
              :bill_payment_allocation_valuation_unsupported,
              :bank_account_gl_account_id_required,
              :bank_transaction_account_dependency_inactive,
              :bank_transaction_account_dependency_missing,
              :bank_transaction_bank_account_inactive,
              :bank_transaction_bank_account_currency_mismatch,
              :api_connection_required,
              :bank_posting_attempt_missing,
              :bank_unpost_target_head_changed,
              :forbidden
            ] do
    VendorBillAutoPost.error_message(reason)
  end

  defp approval_error_message({:missing_posting_slots, _slots} = reason) do
    VendorBillAutoPost.error_message(reason)
  end

  defp approval_error_message({:period_closed, _date} = reason) do
    VendorBillAutoPost.error_message(reason)
  end

  defp approval_error_message({:invalid_payload, _errors} = reason) do
    VendorBillAutoPost.error_message(reason)
  end

  defp approval_error_message(reason) do
    Logger.warning("Document approval failed: #{inspect(reason)}")
    "An unexpected error occurred. Please try again."
  end

  defp parse_date_to_datetime(nil), do: nil
  defp parse_date_to_datetime(""), do: nil

  defp parse_date_to_datetime(date_str) when is_binary(date_str) do
    case Date.from_iso8601(date_str) do
      {:ok, date} -> DateTime.new!(date, ~T[00:00:00], "Etc/UTC") |> DateTime.to_iso8601()
      _ -> nil
    end
  end

  defp load_customers(socket) do
    tenant = socket.assigns.tenant

    Backfill.Resources.Finance.Customer
    |> Ash.Query.for_read(:read, %{}, actor: socket.assigns[:actor], tenant: tenant.id)
    |> Ash.Query.sort(name: :asc)
    |> Ash.Query.load(:addresses)
    |> Ash.read!()
  end

  defp load_items(socket) do
    import Ash.Query

    tenant = socket.assigns.tenant

    Backfill.Resources.Finance.Item
    |> filter(active == true)
    |> sort(name: :asc)
    |> Ash.read!(tenant: tenant.id)
  end

  defp find_matching_customer(_customers, nil), do: {nil, nil}
  defp find_matching_customer(_customers, ""), do: {nil, nil}

  defp find_matching_customer(customers, extracted_name) do
    name_lower = String.downcase(extracted_name)

    # Try exact match first, then substring match
    customer =
      Enum.find(customers, fn c ->
        String.downcase(c.name) == name_lower
      end) ||
        Enum.find(customers, fn c ->
          String.contains?(String.downcase(c.name), name_lower) ||
            String.contains?(name_lower, String.downcase(c.name))
        end)

    if customer, do: {customer, customer.id}, else: {nil, nil}
  end

  defp line_amount_string(line) do
    qty = LineItemsEditor.parse_decimal(line["quantity"], Decimal.new(1))
    rate = LineItemsEditor.parse_decimal(line["rate"] || line["unit_price"])
    Decimal.mult(qty, rate) |> Decimal.to_string()
  end

  defp apply_item_to_line(line, item) do
    item_id = Map.get(item, :id) || Map.get(item, "id")
    revenue_account_id = Map.get(item, :revenue_account_id) || Map.get(item, "revenue_account_id")
    description = Map.get(item, :description) || Map.get(item, "description")
    name = Map.get(item, :name) || Map.get(item, "name")

    line = line |> Map.put("item_id", item_id) |> Map.put("account_id", revenue_account_id)

    if (line["description"] || "") == "",
      do: Map.put(line, "description", description || name),
      else: line
  end

  defp presence(s) when is_binary(s) do
    case String.trim(s) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp presence(_other), do: nil

  defp format_validation_errors(errors) when is_map(errors) do
    Enum.map_join(errors, "; ", fn {field, messages} ->
      msgs = if is_list(messages), do: Enum.join(messages, ", "), else: inspect(messages)
      "#{field}: #{msgs}"
    end)
  end

  defp format_validation_errors(errors), do: inspect(errors)

  defp account_for_slot(slot, tenant, actor) do
    Account
    |> Ash.Query.for_read(:by_slot, %{slot: slot})
    |> Ash.read_one(tenant: tenant.id, actor: actor)
    |> case do
      {:ok, nil} -> {:error, {:missing_slot, slot}}
      result -> result
    end
  end

  defp create_journal_entry_from_statement_txn(
         txn,
         index,
         task,
         bank_account_id,
         expense_account,
         revenue_account,
         tenant,
         actor
       ) do
    amount = Decimal.new(to_string(txn["amount"] || 0))
    abs_amount = Decimal.abs(amount)
    is_debit = txn["type"] == "debit" || Decimal.negative?(amount)
    memo = txn["description"] || "Bank statement import"

    lines =
      if is_debit do
        [
          %{
            "account_id" => expense_account.id,
            "account_code" => expense_account.code,
            "debit_amount" => abs_amount,
            "description" => memo
          },
          %{
            "account_id" => bank_account_id,
            "credit_amount" => abs_amount,
            "description" => memo
          }
        ]
      else
        [
          %{
            "account_id" => bank_account_id,
            "debit_amount" => abs_amount,
            "description" => memo
          },
          %{
            "account_id" => revenue_account.id,
            "account_code" => revenue_account.code,
            "credit_amount" => abs_amount,
            "description" => memo
          }
        ]
      end

    source_id = "bank-statement-#{task.id}-#{index}"
    source_system = "bank_statement_import"
    debit_account_id = if is_debit, do: expense_account.id, else: bank_account_id
    credit_account_id = if is_debit, do: bank_account_id, else: revenue_account.id

    source_evidence =
      ManualJournalSourceEvidence.build(task, txn, index, %{
        bank_account_id: bank_account_id,
        credit_account_id: credit_account_id,
        debit_account_id: debit_account_id,
        source_id: source_id,
        source_system: source_system
      })

    JournalEntryWorkflow.create(
      tenant,
      %{
        "source_id" => source_id,
        "source_system" => source_system,
        "entry_date" => txn["date"],
        "document_date" => txn["date"],
        "effective_date" => txn["date"],
        "memo" => memo,
        "currency" => txn["currency"],
        "lines" => lines,
        "metadata" => %{"statement_transaction" => txn}
      },
      actor: actor,
      actor_provenance: [
        surface: :ui,
        action: :create,
        idempotency_key: "inbox-bank-statement:#{task.id}:#{index}",
        source_evidence: source_evidence
      ]
    )
  end
end
