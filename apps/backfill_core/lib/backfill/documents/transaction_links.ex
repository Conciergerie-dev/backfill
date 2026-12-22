# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.TransactionLinks do
  @moduledoc """
  Fork: the links between uploaded documents and bank transactions, read from both sides,
  and the transactions a reviewer may link by hand to a document that has none.

  A link made by hand lives in the upload's `meta["bank_transaction_id"]`, apart from
  `meta["qonto"]`, which marks the files that came from Qonto.
  """

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Inbox.DocumentApproval.QontoMatch
  alias Backfill.Permissions
  alias Backfill.Repo
  alias Backfill.Resources.Finance.BankTransaction
  alias Backfill.Resources.Inbox.Task
  alias Backfill.Resources.Upload

  @window_days 45
  @max_candidates 5

  @type document :: %{
          upload_id: Ecto.UUID.t(),
          filename: String.t(),
          task_id: Ecto.UUID.t() | nil,
          task_status: atom() | nil
        }

  @doc "The documents linked to each transaction; transactions without any are left out."
  @spec documents_by_transaction(Ecto.UUID.t(), [Ecto.UUID.t()]) ::
          %{Ecto.UUID.t() => [document()]}
  def documents_by_transaction(_tenant_id, []), do: %{}

  def documents_by_transaction(tenant_id, transaction_ids) do
    wanted = MapSet.new(transaction_ids)

    Repo.with_tenant(tenant_id, fn ->
      uploads =
        tenant_id
        |> linked_uploads()
        |> Enum.filter(&MapSet.member?(wanted, QontoMatch.bank_transaction_id(&1)))

      tasks = review_tasks(tenant_id, Enum.map(uploads, & &1.id))

      Enum.group_by(uploads, &QontoMatch.bank_transaction_id/1, fn upload ->
        task = tasks[upload.id]

        %{
          upload_id: upload.id,
          filename: upload.filename,
          task_id: task && task.id,
          task_status: task && task.status
        }
      end)
    end)
  end

  @doc """
  Whether the transaction linked to each upload is the purchase its document shows. Takes
  `{upload_id, total, currency}` tuples; uploads without a linked transaction are left out.
  """
  @spec states(Ecto.UUID.t(), [{Ecto.UUID.t(), term(), String.t() | nil}]) ::
          %{Ecto.UUID.t() => :matched | :mismatch}
  def states(_tenant_id, []), do: %{}

  def states(tenant_id, documents) do
    Repo.with_tenant(tenant_id, fn ->
      links = Map.new(linked_uploads(tenant_id), &{&1.id, QontoMatch.bank_transaction_id(&1)})
      transactions = transactions(tenant_id, Map.values(links))

      for {upload_id, total, currency} <- documents,
          %BankTransaction{} = txn <- [transactions[links[upload_id]]],
          into: %{},
          do: {upload_id, state(txn, total, currency)}
    end)
  end

  defp state(txn, total, currency),
    do: if(QontoMatch.same_purchase?(txn, total, currency), do: :matched, else: :mismatch)

  @doc "The transaction linked to an upload, or nil."
  @spec transaction(Ecto.UUID.t(), map() | nil) :: BankTransaction.t() | nil
  def transaction(tenant_id, upload) do
    if id = QontoMatch.bank_transaction_id(upload),
      do: Repo.with_tenant(tenant_id, fn -> transactions(tenant_id, [id])[id] end)
  end

  @doc "True when a reviewer made the upload's link, which they may then remove."
  @spec by_hand?(map() | nil) :: boolean()
  def by_hand?(%{meta: %{"bank_transaction_id" => id}}) when is_binary(id), do: true
  def by_hand?(_upload), do: false

  @doc """
  Outflows of exactly the document's amount within 45 days of its date, closest first, that
  approval could reconcile with it. Nothing for a document already linked or without a date.
  """
  @spec candidates(Ecto.UUID.t(), map() | nil, term(), String.t() | nil, Date.t() | nil) ::
          [BankTransaction.t()]
  def candidates(tenant_id, %{meta: _} = upload, total, currency, %Date{} = date) do
    with nil <- QontoMatch.bank_transaction_id(upload),
         {:ok, amount} <- Decimal.cast(total) do
      from_date = DateTime.new!(Date.add(date, -@window_days), ~T[00:00:00], "Etc/UTC")
      to_date = DateTime.new!(Date.add(date, @window_days + 1), ~T[00:00:00], "Etc/UTC")

      Repo.with_tenant(tenant_id, fn ->
        BankTransaction
        |> where([t], t.tenant_id == ^tenant_id and t.amount == ^Decimal.negate(amount))
        |> where([t], t.posted_at >= ^from_date and t.posted_at < ^to_date)
        |> Repo.all()
        |> Enum.sort_by(&abs(Date.diff(DateTime.to_date(&1.posted_at), date)))
        |> Enum.filter(&reconcilable?(tenant_id, upload, &1.id, total, currency))
        |> Enum.take(@max_candidates)
      end)
    else
      _linked_or_invalid -> []
    end
  end

  def candidates(_tenant_id, _upload, _total, _currency, _date), do: []

  @doc "Links a document that has no transaction to `transaction_id`, once checked against its amount."
  @spec link(Ecto.UUID.t(), Upload.t(), Ecto.UUID.t(), term(), String.t() | nil, Actor.t() | nil) ::
          {:ok, Upload.t()} | {:error, :forbidden | :not_reconcilable | :already_linked}
  def link(tenant_id, %Upload{} = upload, transaction_id, total, currency, actor) do
    Repo.with_tenant(tenant_id, fn ->
      cond do
        not Permissions.permitted_in_tenant?(actor, tenant_id, "finance:write") ->
          {:error, :forbidden}

        not reconcilable?(tenant_id, upload, transaction_id, total, currency) ->
          {:error, :not_reconcilable}

        true ->
          tenant_id
          |> open_upload(upload.id)
          |> where([u], fragment("NOT ? \\? 'bank_transaction_id'", u.meta))
          |> where([u], fragment("?->'qonto'->>'bank_transaction_id' IS NULL", u.meta))
          |> update([u],
            set: [
              meta:
                fragment(
                  "? || jsonb_build_object('bank_transaction_id', ?::text)",
                  u.meta,
                  ^transaction_id
                )
            ]
          )
          |> write(:already_linked)
      end
    end)
  end

  @doc "Removes a link made by hand from a document still to review; Qonto's own links stay."
  @spec unlink(Ecto.UUID.t(), Upload.t(), Actor.t() | nil) ::
          {:ok, Upload.t()} | {:error, :forbidden | :not_linked}
  def unlink(tenant_id, %Upload{} = upload, actor) do
    Repo.with_tenant(tenant_id, fn ->
      if Permissions.permitted_in_tenant?(actor, tenant_id, "finance:write") do
        tenant_id
        |> open_upload(upload.id)
        |> where([u], fragment("? \\? 'bank_transaction_id'", u.meta))
        |> update([u], set: [meta: fragment("? - 'bank_transaction_id'", u.meta)])
        |> write(:not_linked)
      else
        {:error, :forbidden}
      end
    end)
  end

  defp write(query, none) do
    case query |> select([u], u) |> Repo.update_all([]) do
      {1, [upload]} -> {:ok, upload}
      {0, _} -> {:error, none}
    end
  end

  # An approved document is already booked: its link no longer changes anything.
  defp open_upload(tenant_id, upload_id) do
    open =
      from(t in Task,
        where:
          t.tenant_id == ^tenant_id and t.task_type == :document_review and
            t.status in [:open, :in_progress, :snoozed] and t.source_id == ^upload_id,
        select: 1
      )

    where(Upload, [u], u.tenant_id == ^tenant_id and u.id == ^upload_id and exists(open))
  end

  defp reconcilable?(tenant_id, upload, transaction_id, total, currency) do
    linked = %{meta: Map.put(upload.meta || %{}, "bank_transaction_id", transaction_id)}
    match?({:ok, _match}, QontoMatch.resolve(tenant_id, linked, total, currency))
  end

  defp linked_uploads(tenant_id) do
    Upload
    |> where([u], u.tenant_id == ^tenant_id)
    |> where(
      [u],
      fragment("? \\? 'bank_transaction_id'", u.meta) or fragment("? \\? 'qonto'", u.meta)
    )
    |> order_by([u], asc: u.inserted_at)
    |> Repo.all()
  end

  defp review_tasks(tenant_id, upload_ids) do
    Task
    |> where([t], t.tenant_id == ^tenant_id and t.task_type == :document_review)
    |> where([t], t.source_id in ^upload_ids)
    |> order_by([t], asc: t.inserted_at)
    |> Repo.all()
    |> Map.new(&{&1.source_id, &1})
  end

  defp transactions(tenant_id, ids) do
    ids = Enum.reject(ids, &is_nil/1)

    BankTransaction
    |> where([t], t.tenant_id == ^tenant_id and t.id in ^ids)
    |> Repo.all()
    |> Map.new(&{&1.id, &1})
  end
end
