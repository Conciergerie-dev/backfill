# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.QontoAttachments do
  @moduledoc """
  Brings the attachments of Qonto transactions into the inbox, linked to their operation.

  Each attachment becomes a deposited document (`qonto:<attachment id>`); a file already
  in the company (same SHA-256) is linked instead of deposited again. The link lives in
  the upload's `meta["qonto"]`: attachment ids, bank transaction and operation date.
  """

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Documents.Deposit
  alias Backfill.Repo
  alias Backfill.Resources.Finance.BankTransaction
  alias Backfill.Resources.Upload

  @max_bytes 20 * 1024 * 1024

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
  Imports the attachments of one transaction. `list` returns the transaction's attachments
  (`%{id, file_name, content_type, url}`), `download` the bytes of one URL.
  """
  @spec import(
          map(),
          BankTransaction.t(),
          (BankTransaction.t() -> {:ok, [map()]} | {:error, term()}),
          (String.t() -> {:ok, binary()} | {:error, term()})
        ) ::
          {:ok, %{created: non_neg_integer(), linked: non_neg_integer()}} | {:error, term()}
  def import(tenant, txn, list, download) do
    with {:ok, attachments} <- list.(txn) do
      attachments
      |> Enum.reject(&imported?(tenant.id, &1.id))
      |> Enum.reduce_while({:ok, %{created: 0, linked: 0}}, fn attachment, acc ->
        count(bring(tenant, txn, attachment, download), acc)
      end)
    end
  end

  defp count({:ok, outcome}, {:ok, acc}), do: {:cont, {:ok, Map.update!(acc, outcome, &(&1 + 1))}}
  defp count({:error, _reason} = error, _acc), do: {:halt, error}

  @doc "Qonto attachments of the company whose operation is on or after `date` (UTC day)."
  @spec since(String.t(), Date.t()) :: [Upload.t()]
  def since(tenant_id, %Date{} = date) do
    day = Date.to_iso8601(date)

    Repo.with_tenant(tenant_id, fn ->
      Upload
      |> where([u], u.tenant_id == ^tenant_id)
      |> where([u], fragment("?->'qonto'->>'settled_on' >= ?", u.meta, ^day))
      |> order_by([u], asc: u.inserted_at)
      |> Repo.all()
    end)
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
      case Req.get(url,
             redirect: false,
             retry: false,
             receive_timeout: 30_000,
             decode_body: false
           ) do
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

    qonto = %{
      "attachment_ids" => Enum.uniq((current["attachment_ids"] || []) ++ [attachment_id]),
      "bank_transaction_id" => current["bank_transaction_id"] || txn.id,
      "settled_on" =>
        current["settled_on"] || txn.posted_at |> DateTime.to_date() |> Date.to_iso8601()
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
end
