# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.QontoAutomation do
  @moduledoc """
  Fork: validates alone what a Qonto transaction already proves. Two switches in
  `tenant.automation_settings`, off by default, each holding the time it was turned on:

  - `approve_documents`: documents linked to an outflow of their exact amount (in a foreign
    currency: at a plausible rate), fully read, whose expense account the vendor's approved
    bills or the transaction give;
  - `post_expenses`: outflows whose expense account or matched bill is known.

  The hourly run only takes transactions imported after the switch was turned on; the older ones
  wait for someone to ask for them (`existing: true`). Money coming in is
  left out: posting a customer payment beside its sale invoice would count the revenue twice.
  """

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.ApprovalSettings
  alias Backfill.DocumentExtractionEvidence
  alias Backfill.Documents.Approval
  alias Backfill.Finance.BankTransactionPostingService
  alias Backfill.Inbox.DocumentApproval.ExtractedBill
  alias Backfill.Inbox.DocumentApproval.QontoMatch
  alias Backfill.Platform.ConnectionDefaults
  alias Backfill.Repo
  alias Backfill.Resources.DocumentEdge
  alias Backfill.Resources.Finance.{BankTransaction, Vendor, VendorBill}
  alias Backfill.Resources.Inbox.Task
  alias Backfill.Resources.Upload

  require Logger

  @switches ~w(approve_documents post_expenses)
  # A bill dated further from its payment is more likely misread than late.
  @max_days_apart 90

  @doc "When `switch` was turned on, or nil when it is off."
  @spec since(map(), String.t()) :: DateTime.t() | nil
  def since(tenant, switch) when switch in @switches do
    with value when is_binary(value) <- (tenant.automation_settings || %{})[switch],
         {:ok, since, _offset} <- DateTime.from_iso8601(value) do
      since
    else
      _off -> nil
    end
  end

  @doc "The settings of a submitted form: a switch already on keeps its date."
  @spec from_form(map(), map(), DateTime.t()) :: map()
  def from_form(params, tenant, now \\ DateTime.utc_now()) do
    for switch <- @switches, params[switch] == "true", into: %{} do
      {switch, DateTime.to_iso8601(since(tenant, switch) || now)}
    end
  end

  @doc "What both switches would do on every transaction already here. Changes nothing."
  @spec preview(map()) :: %{
          documents: non_neg_integer(),
          documents_left: [{atom(), pos_integer()}],
          expenses: non_neg_integer(),
          without_account: non_neg_integer(),
          vendors_without_account: non_neg_integer()
        }
  def preview(tenant) do
    Repo.with_tenant(tenant.id, fn ->
      pending = pending_outflows(tenant.id, nil)

      without_account =
        Enum.filter(pending, fn transaction ->
          transaction.transaction_type != "bill_payment" and
            is_nil(BankTransactionPostingService.suggested_account_id(transaction))
        end)

      {ready, left} = sort_documents(tenant, nil)

      %{
        documents: length(ready),
        documents_left:
          left |> Enum.frequencies() |> Enum.sort_by(fn {_reason, count} -> -count end),
        expenses: Enum.count(pending, &postable?(tenant, &1)),
        without_account: length(without_account),
        vendors_without_account:
          without_account |> Enum.uniq_by(&(&1.description || &1.merchant_name)) |> length()
      }
    end)
  end

  @doc """
  Runs the switches that are on; documents first, so their transactions pay the bill.
  `existing: true` also takes the transactions imported before.
  """
  @spec run(map(), keyword()) :: %{documents: non_neg_integer(), expenses: non_neg_integer()}
  def run(tenant, opts \\ []) do
    existing? = Keyword.get(opts, :existing, false)

    %{
      documents: run(tenant, "approve_documents", existing?, &ready_documents/2, &approve/2),
      expenses: run(tenant, "post_expenses", existing?, &ready_transactions/2, &post/2)
    }
  end

  defp run(tenant, switch, existing?, ready, validate) do
    case since(tenant, switch) do
      nil ->
        0

      since ->
        from = if existing?, do: nil, else: since
        items = Repo.with_tenant(tenant.id, fn -> ready.(tenant, from) end)
        # A company that never used the API has no connection yet, and posting asks for one.
        if items != [], do: ConnectionDefaults.ensure_api_connection_id!(tenant)
        Enum.count(items, &validated?(tenant, switch, &1, validate))
    end
  end

  # One refused item stays for a person to handle, and must not hold back the others.
  defp validated?(tenant, switch, item, validate) do
    case validate.(tenant, item) do
      {:ok, _result} -> true
      {:error, reason} -> refused(tenant, switch, item, reason)
    end
  rescue
    error -> refused(tenant, switch, item, error)
  end

  defp refused(tenant, switch, item, reason) do
    Logger.warning(
      "Qonto automation (#{switch}) left #{item.id} to review: #{inspect(reason(reason))}",
      tenant_id: tenant.id
    )

    false
  end

  # The posting service hands back the whole transaction with its reason.
  defp reason({:post, _transaction, reason}), do: reason
  defp reason(reason), do: reason

  defp approve(tenant, upload) do
    Approval.approve(tenant, upload, Actor.for_automation(tenant), %{
      request_id: "qonto-automation:#{upload.id}",
      session_digest: :sha256 |> :crypto.hash(upload.id) |> Base.encode16(case: :lower)
    })
  end

  defp post(tenant, transaction) do
    {:ok, params} = BankTransactionPostingService.suggested_categorize_params(transaction)

    BankTransactionPostingService.categorize_and_post(transaction, params, tenant,
      actor: Actor.for_automation(tenant),
      surface: :api,
      executor_id: "Backfill.Finance.QontoAutomation/post_expenses"
    )
  end

  defp ready_transactions(tenant, since),
    do: tenant.id |> pending_outflows(since) |> Enum.filter(&postable?(tenant, &1))

  # A transaction that was posted once and is pending again was unposted by someone.
  defp pending_outflows(tenant_id, since) do
    posted_before =
      from(edge in DocumentEdge,
        where:
          edge.tenant_id == ^tenant_id and edge.source_document_type == "bank_transaction" and
            edge.source_document_id == parent_as(:transaction).id and
            edge.source_system == "bank_transaction_mutation"
      )

    tenant_id
    |> outflows(since)
    |> where([t], t.status == :pending and not exists(posted_before))
    |> order_by([t], asc: t.posted_at, asc: t.id)
    |> Repo.all()
  end

  defp outflows(tenant_id, since) do
    query =
      from(t in BankTransaction,
        as: :transaction,
        where: t.tenant_id == ^tenant_id and t.source_system == "qonto" and t.amount < 0
      )

    if since, do: where(query, [t], t.inserted_at >= ^since), else: query
  end

  defp postable?(tenant, %{transaction_type: type, expense_account_id: account})
       when type in ["expense", "bank_fee"] and is_binary(account),
       do: not ApprovalSettings.requires_approval?(tenant, "expense")

  defp postable?(tenant, %{transaction_type: "bill_payment"} = transaction) do
    with id when is_binary(id) <- QontoMatch.matched_vendor_bill_id(transaction),
         %VendorBill{} = bill <-
           Repo.one(from(b in VendorBill, where: b.tenant_id == ^tenant.id and b.id == ^id)) do
      bill.approval_status not in [:void, :rejected] and bill.payment_status != :paid and
        QontoMatch.same_purchase?(transaction, bill.total_amount, bill.currency)
    else
      _no_bill -> false
    end
  end

  defp postable?(_tenant, _transaction), do: false

  defp ready_documents(tenant, since), do: tenant |> sort_documents(since) |> elem(0)

  # The uploads to approve, and why each of the others waits for a person.
  defp sort_documents(tenant, since) do
    open =
      from(task in Task,
        join: upload in Upload,
        on: upload.id == task.source_id and upload.tenant_id == task.tenant_id,
        where:
          task.tenant_id == ^tenant.id and task.task_type == :document_review and
            task.status in [:open, :in_progress],
        order_by: [asc: task.inserted_at, asc: task.id],
        select: {task, upload}
      )

    documents =
      for {task, upload} <- Repo.all(open),
          do: {task, upload, QontoMatch.bank_transaction_id(upload)}

    ids = documents |> Enum.map(&elem(&1, 2)) |> Enum.reject(&is_nil/1)

    transactions =
      tenant.id
      |> outflows(since)
      |> where([t], t.id in ^ids)
      |> Repo.all()
      |> Map.new(&{&1.id, &1})

    states =
      Enum.map(documents, fn {task, upload, id} ->
        {document_state(tenant, task, upload, transactions[id]), upload}
      end)

    {ready, left} = Enum.split_with(states, &match?({:ready, _upload}, &1))
    {Enum.map(ready, &elem(&1, 1)), Enum.map(left, &elem(&1, 0))}
  end

  defp document_state(_tenant, _task, _upload, nil), do: :no_transaction

  defp document_state(tenant, task, upload, transaction) do
    with {:read, {:ok, %{result: extracted}}} <-
           {:read, DocumentExtractionEvidence.verify(task, upload)},
         {:purchase, {:ok, proof}} <- {:purchase, ExtractedBill.proof(extracted, tenant)},
         bill = ExtractedBill.payload(extracted, proof, tenant),
         {:read, true} <- {:read, present?(bill["vendor_name"])},
         {:vendor, {:ok, vendor}} <- {:vendor, vendor(tenant.id, bill["vendor_name"])},
         bill = ExtractedBill.in_debited_euros(bill, tenant.id, upload, vendor),
         {:amount, {:ok, {kind, _transaction, _target}}} <-
           {:amount, resolve(tenant, upload, bill)},
         {:reconciled, false} <- {:reconciled, kind == :reconciled_expense},
         {:vat, true} <- {:vat, bill["metadata"]["vat_to_check"] != true},
         {:date, true} <- {:date, near?(bill["bill_date"], transaction.posted_at)},
         {:account, true} <- {:account, known_account?(tenant.id, vendor, upload)},
         {:vat, true} <- {:vat, vat_decided?(tenant, vendor, bill)} do
      :ready
    else
      {reason, _to_review} -> reason
    end
  end

  defp resolve(tenant, upload, bill) do
    case QontoMatch.resolve(tenant.id, upload, bill["total_amount"], bill["currency"]) do
      {:ok, {:pending, transaction}} -> {:ok, {:pending, transaction, nil}}
      other -> other
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp near?(date, %DateTime{} = posted_at) when is_binary(date) do
    case Date.from_iso8601(date) do
      {:ok, date} -> abs(Date.diff(DateTime.to_date(posted_at), date)) <= @max_days_apart
      _invalid -> false
    end
  end

  defp near?(_date, _posted_at), do: false

  # nil is a new vendor, which approval creates; two of the same name need a person.
  defp vendor(tenant_id, name) do
    case Repo.all(
           from(v in Vendor, where: v.tenant_id == ^tenant_id and v.name == ^name, limit: 2)
         ) do
      [vendor] -> {:ok, vendor}
      [] -> {:ok, nil}
      _ambiguous -> :ambiguous
    end
  end

  defp known_account?(tenant_id, vendor, upload) do
    is_binary(
      ExtractedBill.approved_account(tenant_id, vendor) ||
        ExtractedBill.transaction_account(tenant_id, upload)
    )
  end

  defp vat_decided?(tenant, vendor, bill) do
    decision =
      QontoMatch.deductible_vat_decision(
        tenant,
        bill["lines"],
        ExtractedBill.vat_allocation(tenant.id, vendor),
        bill["tax_amount"],
        bill["total_amount"]
      )

    decision != {:error, :vat_deduction_unset}
  end
end
