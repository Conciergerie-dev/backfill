# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.QontoAttachments do
  @moduledoc """
  Brings the attachments of Qonto transactions into the inbox, linked to their operation.

  Each attachment becomes a deposited document (`qonto:<attachment id>`); a file already
  in the company (same SHA-256) is linked instead of deposited again. The link lives in
  the upload's `meta["qonto"]`: attachment ids, bank transaction, operation date and link
  timestamp.
  """

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Documents.Deposit
  alias Backfill.Repo
  alias Backfill.Resources.Finance.BankTransaction
  alias Backfill.Resources.Upload

  require Logger

  @max_bytes 20 * 1024 * 1024
  @recheck_window_days 90
  @outflow_types ~w(expense bank_fee)
  @recheck_statuses [:pending, :posted, :reconciled]
  @permanent_attachment_errors [:attachment_too_large, :attachment_host_refused]

  @doc "Qonto transactions with more attachments than the ones already brought in."
  @spec pending(String.t(), pos_integer()) :: [BankTransaction.t()]
  def pending(tenant_id, limit) do
    Repo.with_tenant(tenant_id, fn ->
      BankTransaction
      |> where([t], t.tenant_id == ^tenant_id and t.source_system == "qonto")
      |> where(
        [t],
        fragment(
          "COALESCE((?->'nativeMetadata'->'qonto'->>'attachmentCount')::int, 0) > (SELECT COALESCE(SUM(jsonb_array_length(u.meta->'qonto'->'attachment_ids')), 0) FROM uploads u WHERE u.tenant_id = ? AND u.meta->'qonto'->>'bank_transaction_id' = ?::text)",
          t.metadata,
          t.tenant_id,
          t.id
        )
      )
      |> order_by([t], desc: t.posted_at)
      |> limit(^limit)
      |> Repo.all()
    end)
  end

  @doc """
  Qonto outflows (`expense`, `bank_fee`) of the last 90 days without a linked upload,
  paginated by `(posted_at, id)` descending.
  """
  @spec missing_attachments(String.t(), pos_integer(), keyword()) :: [BankTransaction.t()]
  def missing_attachments(tenant_id, limit, opts \\ []) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)
    days = Keyword.get(opts, :days, @recheck_window_days)
    cutoff = DateTime.add(now, -days, :day)
    cursor = Keyword.get(opts, :after)

    Repo.with_tenant(tenant_id, fn ->
      BankTransaction
      |> where(
        [t],
        t.tenant_id == ^tenant_id and
          t.source_system == "qonto" and
          t.transaction_type in @outflow_types and
          t.status in @recheck_statuses and
          t.posted_at >= ^cutoff
      )
      |> where(
        [t],
        fragment(
          "NOT EXISTS (SELECT 1 FROM uploads u WHERE u.tenant_id = ? AND u.meta->'qonto'->>'bank_transaction_id' = ?::text)",
          t.tenant_id,
          t.id
        )
      )
      |> apply_cursor(cursor)
      |> order_by([t], desc: t.posted_at, desc: t.id)
      |> limit(^limit)
      |> Repo.all()
    end)
  end

  defp apply_cursor(query, nil), do: query

  defp apply_cursor(query, {%DateTime{} = posted_at, id}) when is_binary(id) do
    where(query, [t], t.posted_at < ^posted_at or (t.posted_at == ^posted_at and t.id < ^id))
  end

  @doc """
  Imports the attachments of one transaction. `list` returns the transaction's attachments
  (`%{id, file_name, content_type, url}`), `download` the bytes of one URL.
  """
  @spec import(
          map(),
          BankTransaction.t(),
          (BankTransaction.t() -> {:ok, [map()]} | {:error, term()}),
          (String.t() -> {:ok, binary()} | {:error, term()})
        ) ::
          {:ok,
           %{
             created: non_neg_integer(),
             linked: non_neg_integer(),
             skipped: non_neg_integer()
           }}
          | {:error, term()}
  def import(tenant, txn, list, download) do
    with {:ok, attachments} <- list.(txn) do
      attachments
      |> Enum.reject(&imported?(tenant.id, &1.id))
      |> Enum.reduce_while({:ok, %{created: 0, linked: 0, skipped: 0}}, fn attachment, acc ->
        count(bring(tenant, txn, attachment, download), acc, tenant, txn, attachment)
      end)
    end
  end

  defp count({:ok, outcome}, {:ok, acc}, _tenant, _txn, _attachment),
    do: {:cont, {:ok, Map.update!(acc, outcome, &(&1 + 1))}}

  defp count({:error, reason}, {:ok, acc}, tenant, txn, attachment)
       when reason in @permanent_attachment_errors do
    Logger.warning("Qonto attachments: attachment #{attachment.id} skipped (#{reason})",
      tenant_id: tenant.id,
      bank_transaction_id: txn.id
    )

    {:cont, {:ok, Map.update!(acc, :skipped, &(&1 + 1))}}
  end

  defp count({:error, _reason} = error, _acc, _tenant, _txn, _attachment), do: {:halt, error}

  @doc """
  Qonto attachments of the company filtered by operation day (`:since`), link/import day
  (`:imported_since`, falling back to `inserted_at` UTC when `linked_at` is absent), or both.
  """
  @spec list(String.t(), keyword()) :: [Upload.t()]
  def list(tenant_id, opts) when is_list(opts) do
    since_date = Keyword.get(opts, :since)
    imported_since_date = Keyword.get(opts, :imported_since)

    Repo.with_tenant(tenant_id, fn ->
      Upload
      |> where([u], u.tenant_id == ^tenant_id)
      |> where([u], fragment("? \\? 'qonto'", u.meta))
      |> filter_since(since_date)
      |> filter_imported_since(imported_since_date)
      |> order_by([u], asc: u.inserted_at, asc: u.id)
      |> Repo.all()
    end)
  end

  @doc "Qonto attachments of the company whose operation is on or after `date` (UTC day)."
  @spec since(String.t(), Date.t()) :: [Upload.t()]
  def since(tenant_id, %Date{} = date), do: list(tenant_id, since: date)

  defp filter_since(query, nil), do: query

  defp filter_since(query, %Date{} = date) do
    day = Date.to_iso8601(date)
    where(query, [u], fragment("?->'qonto'->>'settled_on' >= ?", u.meta, ^day))
  end

  defp filter_imported_since(query, nil), do: query

  defp filter_imported_since(query, %Date{} = date) do
    start_of_day = DateTime.new!(date, ~T[00:00:00], "Etc/UTC")

    where(
      query,
      [u],
      fragment(
        "COALESCE(NULLIF(?->'qonto'->>'linked_at', '')::timestamptz, ? AT TIME ZONE 'UTC') >= ?",
        u.meta,
        u.inserted_at,
        ^start_of_day
      )
    )
  end

  @doc "A Qonto-linked upload of the company, nil otherwise."
  @spec get(String.t(), String.t()) :: Upload.t() | nil
  def get(tenant_id, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        Repo.with_tenant(tenant_id, fn ->
          Upload
          |> where([u], u.tenant_id == ^tenant_id and u.id == ^id)
          |> where([u], fragment("? \\? 'qonto'", u.meta))
          |> Repo.one()
        end)

      :error ->
        nil
    end
  end

  @doc "Qonto hands out presigned URLs of its own domain or of its S3 storage, over https."
  @spec allowed_url?(String.t()) :: boolean()
  def allowed_url?(url) when is_binary(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host} when is_binary(host) ->
        host == "qonto.com" or String.ends_with?(host, [".qonto.com", ".amazonaws.com"])

      _other ->
        false
    end
  end

  def allowed_url?(_url), do: false

  @doc "Downloads a presigned attachment URL: no redirect, no credentials, bounded size."
  @spec download(String.t()) :: {:ok, binary()} | {:error, atom()}
  def download(url) do
    if allowed_url?(url) do
      options =
        [receive_timeout: 30_000]
        |> Keyword.merge(req_options())
        |> Keyword.merge(redirect: false, retry: false, decode_body: false)

      case Req.get(url, options) do
        {:ok, %{status: 200, body: body}}
        when is_binary(body) and byte_size(body) <= @max_bytes ->
          {:ok, body}

        {:ok, %{status: 200}} ->
          {:error, :attachment_too_large}

        _other ->
          {:error, :download_failed}
      end
    else
      {:error, :attachment_host_refused}
    end
  end

  defp req_options do
    :backfill_core
    |> Application.get_env(__MODULE__, [])
    |> Keyword.get(:req_options, [])
  end

  defp bring(tenant, txn, attachment, download) do
    with {:ok, content} <- download.(attachment.url) do
      sha = :sha256 |> :crypto.hash(content) |> Base.encode16(case: :lower)
      place(same_file(tenant.id, sha), tenant, txn, attachment, content)
    end
  end

  defp place(%Upload{} = upload, tenant, txn, attachment, _content) do
    with :ok <- link(tenant.id, upload, attachment.id, txn), do: {:ok, :linked}
  end

  defp place(nil, tenant, txn, attachment, content),
    do: deposit(tenant, txn, attachment, content)

  defp deposit(tenant, txn, attachment, content) do
    attrs = %{
      filename: attachment.file_name || "#{attachment.id}.pdf",
      content_type: attachment.content_type || "application/pdf",
      content: content,
      external_reference: "qonto:" <> attachment.id,
      source: %{"kind" => "qonto"}
    }

    case Deposit.deposit(tenant, attrs, service_actor(tenant)) do
      {result, upload} when result in [:created, :existing] ->
        with :ok <- link(tenant.id, upload, attachment.id, txn), do: {:ok, :created}

      {:error, _reason} = error ->
        error
    end
  end

  # The sync acts for the company itself: no user, admin rights within this tenant only.
  defp service_actor(tenant),
    do: %Actor{
      user: nil,
      tenant_user: nil,
      tenant: tenant,
      role: :admin,
      api_client_name: "Qonto attachments"
    }

  defp imported?(tenant_id, attachment_id) do
    Repo.with_tenant(tenant_id, fn ->
      Upload
      |> where([u], u.tenant_id == ^tenant_id)
      |> where(
        [u],
        fragment("?->>'external_reference' = ?", u.meta, ^("qonto:" <> attachment_id)) or
          fragment("?->'qonto'->'attachment_ids' \\? ?", u.meta, ^attachment_id)
      )
      |> Repo.exists?()
    end)
  end

  defp same_file(tenant_id, sha) do
    Repo.with_tenant(tenant_id, fn ->
      Upload
      |> where([u], u.tenant_id == ^tenant_id and u.sha256 == ^sha)
      |> order_by([u], asc: u.inserted_at)
      |> limit(1)
      |> Repo.one()
    end)
  end

  # First link wins: a file attached to two operations keeps the first one, gains both ids.
  defp link(tenant_id, upload, attachment_id, txn) do
    current = Map.get(upload.meta || %{}, "qonto", %{})
    existing_ids = current["attachment_ids"] || []

    qonto = %{
      "attachment_ids" => Enum.uniq(existing_ids ++ [attachment_id]),
      "bank_transaction_id" => current["bank_transaction_id"] || txn.id,
      "settled_on" => current["settled_on"] || settled_on(txn),
      "linked_at" => linked_at(current, existing_ids, attachment_id)
    }

    meta = Map.put(upload.meta || %{}, "qonto", qonto)

    Repo.with_tenant(tenant_id, fn ->
      Upload
      |> where([u], u.tenant_id == ^tenant_id and u.id == ^upload.id)
      |> Repo.update_all(set: [meta: meta])
    end)
    |> case do
      {1, _} -> :ok
      _other -> {:error, :link_failed}
    end
  end

  defp settled_on(txn), do: txn.posted_at |> DateTime.to_date() |> Date.to_iso8601()

  defp linked_at(%{"linked_at" => ts}, existing_ids, attachment_id)
       when is_binary(ts) and ts != "" do
    if attachment_id in existing_ids, do: ts, else: DateTime.utc_now() |> DateTime.to_iso8601()
  end

  defp linked_at(_current, _existing_ids, _attachment_id),
    do: DateTime.utc_now() |> DateTime.to_iso8601()
end
