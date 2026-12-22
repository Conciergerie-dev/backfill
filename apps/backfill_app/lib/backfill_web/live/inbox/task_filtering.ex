# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.InboxLive.TaskFiltering do
  @moduledoc """
  Task loading, filtering, sorting, and display item normalization for the inbox.

  All public functions accept a socket and return a socket (not `{:noreply, socket}`).
  """
  import Phoenix.Component, only: [assign: 3]

  alias Backfill.Documents.TransactionLinks
  alias Backfill.Domains.Banking
  alias Backfill.Quarantine
  alias Backfill.Resources.Inbox.Task, as: InboxTask
  alias Backfill.Vat.Amounts
  alias Backfill.Vat.Deduction
  alias BackfillWeb.InboxLive.DocumentReview

  require Ash.Query

  # ============================================================================
  # Main loading
  # ============================================================================

  def load_tasks(socket) do
    tenant_id = socket.assigns.tenant.id
    actor = socket.assigns[:actor]
    type_filter = socket.assigns.type_filter
    status_filter = socket.assigns.status_filter
    search = socket.assigns[:search] || ""

    # Always show transactions in "open" and "all" status views (they're always actionable)
    show_transactions? = status_filter in ["open", "all"]

    # --- Load pending bank transactions needing attention ---
    transaction_items = transaction_items(tenant_id, actor, show_transactions?)

    # --- Load inbox tasks (exclude uncategorized_transaction type — handled above) ---
    inbox_query =
      InboxTask
      |> apply_status_filter(status_filter)
      |> Ash.Query.filter(task_type != :uncategorized_transaction)
      |> apply_sort(status_filter)

    inbox_items =
      case Ash.read(inbox_query, tenant: tenant_id) do
        {:ok, tasks} -> document_items(tasks, socket.assigns.tenant)
        _ -> []
      end

    # --- Merge all items ---
    all_items = transaction_items ++ inbox_items

    # --- Apply search filter across display items ---
    all_items = search_items(all_items, search)

    # --- Sort ---
    sort_field = socket.assigns[:sort_field]
    sort_dir = socket.assigns[:sort_dir]
    all_items = sort_display_items(all_items, status_filter, sort_field, sort_dir)

    # --- Calculate counts by tab (from full unfiltered+unsearched merged list) ---
    # Reload without search for accurate counts
    all_for_counts =
      if search != "" do
        transaction_items ++ inbox_items
      else
        all_items
      end

    counts_by_type = counts_by_type(all_for_counts)

    # --- Apply tab filter ---
    filtered_items = apply_tab_filter(all_items, type_filter)

    # --- Calculate status counts (inbox tasks only, independent of tab) ---
    all_inbox_tasks =
      case Ash.read(
             Ash.Query.filter(InboxTask, task_type != :uncategorized_transaction),
             tenant: tenant_id
           ) do
        {:ok, tasks} -> tasks
        _ -> []
      end

    # Transaction count for open status
    txn_count = transaction_items |> Enum.map(&(1 + length(&1.similar_ids))) |> Enum.sum()

    status_counts = status_counts(all_inbox_tasks, txn_count)

    # --- Pagination ---
    filtered_count = length(filtered_items)
    total_pages = max(1, ceil(filtered_count / socket.assigns.per_page))
    page = min(socket.assigns.page, total_pages)

    paginated_items =
      filtered_items
      |> Enum.drop((page - 1) * socket.assigns.per_page)
      |> Enum.take(socket.assigns.per_page)

    socket
    |> assign(:tasks, paginated_items)
    |> assign(:total_count, filtered_count)
    |> assign(:total_pages, total_pages)
    |> assign(:page, page)
    |> assign(:counts_by_type, counts_by_type)
    |> assign(:status_counts, status_counts)
    |> assign(:vat_setting_missing?, vat_setting_missing?(all_inbox_tasks, socket.assigns.tenant))
  end

  # Fork: a purchase with VAT cannot be posted before the company says whether it deducts it;
  # said here, while the document is reviewed, rather than when posting is refused.
  defp vat_setting_missing?(tasks, tenant) do
    Deduction.setting(tenant.vat_settings) == :unset and
      Enum.any?(tasks, &purchase_with_vat?(&1, tenant))
  end

  defp purchase_with_vat?(%{task_type: :document_review, status: status} = task, tenant)
       when status in [:open, :in_progress] do
    metadata = task.metadata || %{}

    purchase? =
      case metadata["document_type"] do
        "receipt" -> true
        "invoice" -> DocumentReview.direction(task, tenant, %{}) == :purchase
        _other -> false
      end

    purchase? and vat?(Amounts.from_extraction(metadata, "invoice"))
  end

  defp purchase_with_vat?(_task, _tenant), do: false

  defp vat?(amounts) do
    [amounts.tax_amount | Enum.map(amounts.breakdown, & &1.tax_amount)]
    |> Enum.any?(&(&1 && Decimal.positive?(&1)))
  end

  # ============================================================================
  # Formatting helpers
  # ============================================================================

  def format_amount(nil), do: "—"

  def format_amount(amount),
    do: BackfillWeb.Helpers.Formatting.format_currency(amount, "USD")

  # ============================================================================
  # Private helpers
  # ============================================================================

  defp transaction_items(_tenant_id, _actor, false), do: []

  defp transaction_items(tenant_id, actor, true) do
    case Banking.list_bank_transactions_needing_attention(tenant: tenant_id, actor: actor) do
      {:ok, txns} ->
        items = txns |> Enum.map(&transaction_to_display_item/1) |> mark_documented(tenant_id)
        group_similar(items, Map.new(txns, &{&1.id, &1}))

      _ ->
        []
    end
  end

  defp counts_by_type(all_for_counts) do
    all_for_counts
    |> Enum.reduce(
      %{all: 0, transactions: 0, document_review: 0, drafts: 0, errors: 0},
      fn item, acc ->
        # A grouped row counts each of its transactions, as the navigation badge does.
        size = 1 + length(item.similar_ids)
        acc = Map.update!(acc, :all, &(&1 + size))

        case {item.source, item.task_type} do
          {:bank_transaction, _} ->
            Map.update!(acc, :transactions, &(&1 + size))

          {:inbox_task, type} when type in [:journal_entry_review, :payment_review] ->
            Map.update!(acc, :drafts, &(&1 + 1))

          {:inbox_task, :document_review} ->
            Map.update!(acc, :document_review, &(&1 + 1))

          {:inbox_task, t} when t in [:import_error, :policy_failure] ->
            Map.update!(acc, :errors, &(&1 + 1))

          _ ->
            acc
        end
      end
    )
  end

  defp status_counts(all_inbox_tasks, txn_count) do
    all_inbox_tasks
    |> Enum.reduce(%{open: txn_count, resolved: 0, dismissed: 0, all: txn_count}, fn task, acc ->
      acc = Map.update!(acc, :all, &(&1 + 1))

      case task.status do
        s when s in [:open, :in_progress] -> Map.update!(acc, :open, &(&1 + 1))
        :resolved -> Map.update!(acc, :resolved, &(&1 + 1))
        :dismissed -> Map.update!(acc, :dismissed, &(&1 + 1))
        _ -> acc
      end
    end)
  end

  defp search_items(all_items, search) do
    if search != "" do
      search_lower = String.downcase(search)

      Enum.filter(all_items, fn item ->
        String.contains?(String.downcase(item.title || ""), search_lower) or
          String.contains?(String.downcase(item.description || ""), search_lower)
      end)
    else
      all_items
    end
  end

  defp apply_status_filter(query, "open"),
    do: Ash.Query.filter(query, status in [:open, :in_progress])

  defp apply_status_filter(query, "resolved"),
    do: Ash.Query.filter(query, status == :resolved)

  defp apply_status_filter(query, "dismissed"),
    do: Ash.Query.filter(query, status == :dismissed)

  defp apply_status_filter(query, "all"), do: query
  defp apply_status_filter(query, _), do: Ash.Query.filter(query, status in [:open, :in_progress])

  defp apply_sort(query, status) when status in ["resolved", "dismissed"] do
    Ash.Query.sort(query, updated_at: :desc)
  end

  defp apply_sort(query, _status) do
    Ash.Query.sort(query,
      priority: {:asc, %{order: [:high, :normal, :low]}},
      inserted_at: :asc
    )
  end

  # Which documents have their transaction, and whether it is the purchase they show.
  defp document_items(tasks, tenant) do
    states =
      TransactionLinks.states(
        tenant.id,
        for %{task_type: :document_review, source_id: upload_id, metadata: metadata} = task <-
              tasks,
            is_binary(upload_id) and purchase?(task, tenant) do
          currency = metadata["currency"]

          {upload_id, metadata["total_amount"] || metadata["receipt_total"],
           if(currency in [nil, ""], do: tenant.functional_currency || "EUR", else: currency)}
        end
      )

    Enum.map(tasks, &%{task_to_display_item(&1) | link: states[&1.source_id]})
  end

  defp purchase?(%{metadata: %{"document_type" => "receipt"}}, _tenant), do: true

  defp purchase?(%{metadata: %{"document_type" => "invoice"}} = task, tenant),
    do: DocumentReview.direction(task, tenant, %{}) == :purchase

  defp purchase?(_task, _tenant), do: false

  # Transactions that already have a document in the company.
  defp mark_documented(items, tenant_id) do
    documents = TransactionLinks.documents_by_transaction(tenant_id, Enum.map(items, & &1.id))
    Enum.map(items, &%{&1 | link: if(documents[&1.id], do: :documented)})
  end

  # One row per bank description and direction, as a rule made from it would match them.
  defp group_similar(items, txns) do
    items
    |> Enum.group_by(fn item ->
      txn = txns[item.id]
      text = txn.description || txn.merchant_name

      if is_nil(text) or txn.transaction_type == "bill_payment" or item.link,
        do: item.id,
        else: {String.downcase(text), Decimal.negative?(txn.amount)}
    end)
    |> Enum.map(fn {_key, [item | others]} ->
      %{item | similar_ids: Enum.map(others, & &1.id)}
    end)
  end

  # --- Display item normalizers ---

  defp task_to_display_item(task) do
    %{
      id: task.id,
      source: :inbox_task,
      task_type: task.task_type,
      title: task.title,
      description: task.description,
      status: task.status,
      date: task.inserted_at,
      priority: task.priority,
      gl_replay_retired?:
        task.task_type == :import_error and
          Quarantine.gl_replay_retired?((task.metadata || %{})["workflow"]),
      link: nil,
      similar_ids: []
    }
  end

  defp transaction_to_display_item(txn) do
    uncategorized? = txn.transaction_type in [nil, "", "other"]

    description =
      if uncategorized? do
        "#{format_amount(txn.amount)} · Needs categorization"
      else
        "#{format_amount(txn.amount)} · #{format_transaction_type(txn.transaction_type)} · Needs categorization"
      end

    %{
      id: txn.id,
      source: :bank_transaction,
      task_type: if(uncategorized?, do: :uncategorized_transaction, else: :needs_account),
      title: txn.merchant_name || txn.description || "Uncategorized Transaction",
      description: description,
      status: :open,
      date: txn.posted_at || txn.inserted_at,
      priority: if(uncategorized?, do: :high, else: :normal),
      gl_replay_retired?: false,
      link: nil,
      similar_ids: []
    }
  end

  defp format_transaction_type("expense"), do: "Expense"
  defp format_transaction_type("deposit"), do: "Deposit"
  defp format_transaction_type("transfer_in"), do: "Transfer In"
  defp format_transaction_type("transfer_out"), do: "Transfer Out"
  defp format_transaction_type("bank_fee"), do: "Bank Fee"
  defp format_transaction_type("refund"), do: "Refund"
  defp format_transaction_type("credit_card_charge"), do: "Credit Card Charge"
  defp format_transaction_type("credit_card_payment"), do: "CC Payment"
  defp format_transaction_type("credit_card_credit"), do: "CC Credit"
  defp format_transaction_type("invoice_payment"), do: "Invoice Payment"
  defp format_transaction_type("bill_payment"), do: "Bill Payment"
  defp format_transaction_type(other), do: other

  # --- Tab filtering ---

  defp apply_tab_filter(items, "drafts"),
    do: Enum.filter(items, &(&1.task_type in [:journal_entry_review, :payment_review]))

  defp apply_tab_filter(items, "all"), do: items

  defp apply_tab_filter(items, "transactions") do
    Enum.filter(items, &(&1.source == :bank_transaction))
  end

  defp apply_tab_filter(items, "document_review") do
    Enum.filter(items, &(&1.source == :inbox_task and &1.task_type == :document_review))
  end

  defp apply_tab_filter(items, "errors") do
    Enum.filter(
      items,
      &(&1.source == :inbox_task and &1.task_type in [:import_error, :policy_failure])
    )
  end

  defp apply_tab_filter(items, _), do: items

  # --- Sorting display items ---

  defp sort_display_items(items, _status, sort_field, sort_dir)
       when is_binary(sort_field) and sort_dir in [:asc, :desc] do
    Enum.sort_by(
      items,
      fn item -> sort_key(item, sort_field) end,
      sort_comparator(sort_field, sort_dir)
    )
  end

  defp sort_display_items(items, status, _sort_field, _sort_dir)
       when status in ["resolved", "dismissed"] do
    Enum.sort_by(items, & &1.date, {:desc, DateTime})
  end

  defp sort_display_items(items, _status, _sort_field, _sort_dir) do
    priority_order = %{high: 0, normal: 1, low: 2}

    Enum.sort_by(items, fn item ->
      {Map.get(priority_order, item.priority, 1), item.date}
    end)
  end

  defp sort_key(item, "date"), do: item.date
  defp sort_key(item, "type"), do: to_string(item.task_type)
  defp sort_key(item, "title"), do: String.downcase(item.title || "")
  defp sort_key(item, "status"), do: to_string(item.status)
  defp sort_key(item, _), do: item.date

  defp sort_comparator("date", dir), do: {dir, DateTime}
  defp sort_comparator(_field, dir), do: dir
end
