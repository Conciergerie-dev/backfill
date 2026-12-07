# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Assistant.FinanceInbox do
  @moduledoc """
  Actor-scoped Finance Inbox reads and invoice review corrections for the assistant.

  Corrections are saved beside the authenticated extraction and only prefill the
  inbox review form. The user still creates the invoice from the inbox.
  """
  import Ecto.Query
  alias Ash.Resource.Info, as: ResourceInfo
  alias Backfill.{Assistant, DocumentExtractionEvidence, Repo}
  alias Backfill.Assistant.{Attachments, RecordContext}
  alias Backfill.Domains.{Banking, Finance, Import, Inbox, Ledger}
  alias Backfill.Money.Currency
  alias Backfill.Resources.Inbox.Task

  require Ash.Query

  @limit 25
  @statuses %{
    "open" => [:open, :in_progress],
    "resolved" => [:resolved],
    "dismissed" => [:dismissed]
  }
  @task_types %{
    "transactions" => [],
    "documents" => [:document_review],
    "drafts" => [:journal_entry_review, :payment_review],
    "errors" => [:import_error, :policy_failure]
  }
  @header_fields ~w(customer_id invoice_number invoice_date due_date terms currency notes)

  @doc "Lists inbox items the way the Finance Inbox page does, newest first."
  def list(actor, input) do
    category = input["category"] || "all"
    status = input["status"] || "open"
    text = String.downcase(input["query"] || "")

    with {:ok, transactions} <- transactions(actor, category, status),
         {:ok, tasks} <- tasks(actor, category, status) do
      items =
        (transactions ++ tasks)
        |> Enum.filter(
          &String.contains?(String.downcase("#{&1.title} #{&1[:description]}"), text)
        )
        |> Enum.sort_by(& &1.date, {:desc, DateTime})

      {:ok, %{inbox_items: Enum.take(items, @limit), total: length(items)}}
    end
  end

  @doc "Reads one inbox task or bank transaction, optionally with the task's source file."
  def view(actor, id, include_file?) do
    case Assistant.selected_record(actor, %{"type" => "inbox_task", "id" => id}) do
      {:ok, %{} = item} ->
        case include_file? && source_file(actor, item) do
          {:ok, block} -> {:ok, %{item: item}, [block]}
          {:error, reason} -> {:ok, %{item: item, file_error: reason}}
          false -> {:ok, %{item: item}}
        end

      _task_missing ->
        case Assistant.selected_record(actor, %{"type" => "bank_transaction", "id" => id}) do
          {:ok, %{} = transaction} ->
            {:ok, %{item: Map.put(transaction, :type, "bank_transaction")}}

          _ ->
            {:error, "Inbox item not found. Use an id from list_inbox_items."}
        end
    end
  end

  @doc """
  Saves validated corrections to an open invoice review. Returns the applied
  changes as the proposal payload and a summary as its result.
  """
  def revise_invoice(actor, input) do
    opts = Assistant.opts(actor)
    key = DocumentExtractionEvidence.review_draft_key()

    with {:ok, %{id: id}} <- Inbox.get_task(input["task_id"], opts),
         %Task{} = task <-
           Repo.one(
             from(task in Task,
               where: task.id == ^id and task.tenant_id == ^actor.tenant.id,
               lock: "FOR UPDATE"
             )
           ),
         true <-
           task.task_type == :document_review and task.status in [:open, :in_progress] and
             task.metadata["document_type"] == "invoice",
         {:ok, changes} <- invoice_changes(actor, task, input),
         metadata = Map.update(task.metadata, key, changes, &Map.merge(&1, changes)),
         {:ok, task} <- Inbox.update_task(task, %{metadata: metadata}, opts) do
      document = RecordContext.document_summary(task)

      {:ok, Map.put(changes, "task_id", task.id),
       %{
         "task_id" => task.id,
         "state" => "saved",
         "fields" => Map.keys(changes),
         "invoice_number" => document["invoice_number"],
         "line_subtotal" =>
           Decimal.to_string(line_subtotal(document["line_items"] || []), :normal),
         "extracted_total" => document["total_amount"]
       }}
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      _ -> {:error, "Choose an open invoice document from the Finance Inbox."}
    end
  end

  defp line_subtotal(lines) do
    Enum.reduce(lines, Decimal.new(0), fn line, total ->
      case Decimal.parse(line["amount"] || "") do
        {amount, ""} -> Decimal.add(total, amount)
        _ -> total
      end
    end)
  end

  defp transactions(actor, category, status)
       when category in ["all", "transactions"] and status in ["open", "all"] do
    with {:ok, transactions} <-
           Banking.list_bank_transactions_needing_attention(Assistant.opts(actor)) do
      {:ok,
       Enum.map(transactions, fn transaction ->
         %{
           id: transaction.id,
           type: "bank_transaction",
           title: transaction.merchant_name || transaction.description || "Bank transaction",
           description: "#{transaction.currency} #{transaction.amount} · needs categorization",
           transaction_type: transaction.transaction_type,
           status: :open,
           date: transaction.posted_at
         }
       end)}
    end
  end

  defp transactions(_actor, _category, _status), do: {:ok, []}

  defp tasks(actor, category, status) do
    statuses =
      @statuses[status] || ResourceInfo.attribute(Task, :status).constraints[:one_of]

    types =
      @task_types[category] ||
        ResourceInfo.attribute(Task, :task_type).constraints[:one_of] --
          [:uncategorized_transaction]

    Task
    |> Ash.Query.for_read(:read, %{}, Assistant.opts(actor))
    |> Ash.Query.filter(status in ^statuses and task_type in ^types)
    |> Ash.read()
    |> case do
      {:ok, tasks} ->
        {:ok,
         Enum.map(tasks, fn task ->
           %{
             id: task.id,
             type: "inbox_task",
             task_type: task.task_type,
             document_type: task.metadata["document_type"],
             title: task.title,
             description: task.description,
             status: task.status,
             priority: task.priority,
             date: task.inserted_at
           }
           |> Map.reject(fn {_key, value} -> is_nil(value) end)
         end)}

      error ->
        error
    end
  end

  defp source_file(actor, %{source_type: "upload", source_id: upload_id})
       when is_binary(upload_id) do
    case Import.get_upload(upload_id, Assistant.opts(actor)) do
      {:ok, upload} -> Attachments.upload_block(upload)
      _ -> {:error, "The source file is unavailable."}
    end
  end

  defp source_file(_actor, _item), do: {:error, "This inbox item has no source file."}

  defp invoice_changes(actor, task, input) do
    opts = Assistant.opts(actor)
    changes = Map.take(input, @header_fields)
    currencies = Enum.map(Currency.options(actor.tenant, nil), &elem(&1, 1))

    currency =
      changes["currency"] || RecordContext.document_summary(task)["currency"] ||
        actor.tenant.functional_currency

    with true <-
           is_nil(changes["customer_id"]) or
             match?({:ok, _}, Finance.get_canonical_customer(changes["customer_id"], opts)),
         true <-
           Enum.all?(
             ["invoice_date", "due_date"],
             &(is_nil(changes[&1]) or match?({:ok, _}, Date.from_iso8601(changes[&1])))
           ),
         true <- is_nil(changes["currency"]) or changes["currency"] in currencies,
         {:ok, lines} <- review_lines(actor, input["lines"], currency) do
      {:ok, if(lines, do: Map.put(changes, "line_items", lines), else: changes)}
    else
      false ->
        {:error,
         "Use a customer from find_customers, YYYY-MM-DD dates, and one of this company's currencies: #{Enum.join(currencies, ", ")}."}

      error ->
        error
    end
  end

  defp review_lines(_actor, nil, _currency), do: {:ok, nil}

  defp review_lines(actor, lines, currency) do
    opts = Assistant.opts(actor)

    Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, reviewed} ->
      case review_line(line, currency, opts) do
        {:ok, reviewed_line} -> {:cont, {:ok, reviewed ++ [reviewed_line]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp review_line(line, currency, opts) do
    with {:ok, item} <-
           if(line["item_id"],
             do: Finance.get_canonical_item(line["item_id"], opts),
             else: {:ok, nil}
           ),
         item = item || %{},
         true <- Map.get(item, :active, true),
         account_id = line["account_id"] || Map.get(item, :revenue_account_id),
         true <-
           is_nil(account_id) or
             match?({:ok, %{active: true}}, Ledger.get_canonical_account(account_id, opts)),
         {quantity, ""} <- Decimal.parse(line["quantity"]),
         {rate, ""} <- Decimal.parse(line["rate"]),
         {:ok, amount} <- Currency.round(Decimal.mult(quantity, rate), currency) do
      {:ok,
       %{
         "item_id" => Map.get(item, :id),
         "item_name" => Map.get(item, :name),
         "account_id" => account_id,
         "description" =>
           line["description"] || Map.get(item, :description) || Map.get(item, :name),
         "quantity" => Decimal.to_string(quantity, :normal),
         "rate" => Decimal.to_string(rate, :normal),
         "amount" => Decimal.to_string(amount, :normal)
       }}
    else
      _ ->
        {:error,
         "Each line needs a numeric quantity and rate. item_id must be an active product or service from find_items, and account_id an active account."}
    end
  end
end
