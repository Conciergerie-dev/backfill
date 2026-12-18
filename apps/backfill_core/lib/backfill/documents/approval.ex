# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.Approval do
  @moduledoc """
  Fork: approves a deposited document on behalf of the API key, as extracted.

  An extracted purchase invoice or receipt becomes a draft vendor bill, or joins the bill
  of the same purchase. Only a document awaiting review can be approved.
  """

  alias Backfill.Actor
  alias Backfill.Documents.Status
  alias Backfill.Domains.Inbox
  alias Backfill.Inbox.DocumentApproval
  alias Backfill.Permissions
  alias Backfill.Repo
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Vat.Accounts

  import Ecto.Query

  @type result :: %{record_type: String.t(), record_id: Ecto.UUID.t(), merged: boolean()}

  @spec approve(map(), map(), Actor.t(), DocumentApproval.request_identity()) ::
          {:ok, result()}
          | {:error,
             :forbidden
             | {:not_awaiting_review, String.t()}
             | :document_type_not_supported
             | :no_expense_account
             | :probable_duplicate
             | term()}
  def approve(tenant, upload, actor, request_identity) do
    task = Inbox.get_task_for_source!("upload", upload.id, tenant: tenant.id, authorize?: false)

    cond do
      not authorized?(tenant, actor) ->
        {:error, :forbidden}

      # An approved document still answers its own key's retry with the same record.
      Status.classify(upload, task).status in ["awaiting_review", "approved"] ->
        tenant
        |> DocumentApproval.approve_extracted(task.id, actor, request_identity)
        |> tap(&ensure_vat_account(&1, tenant, actor))
        |> result(upload, task)

      true ->
        {:error, {:not_awaiting_review, Status.classify(upload, task).status}}
    end
  end

  # Outside the approval transaction: Ash notifications (audit) are lost inside one.
  defp ensure_vat_account({:ok, %{document_id: _id, record_type: "expense"}}, _tenant, _actor),
    do: :ok

  defp ensure_vat_account({:ok, %{document_id: id}}, tenant, actor),
    do: Accounts.ensure_for_purchase(tenant, actor, latest_lines(tenant.id, id))

  defp ensure_vat_account(_result, _tenant, _actor), do: :ok

  defp latest_lines(tenant_id, document_id) do
    query =
      from(row in CanonicalVersion,
        where:
          row.tenant_id == ^tenant_id and row.document_id == ^document_id and row.latest == true,
        select: row.payload
      )

    case Repo.with_tenant(tenant_id, fn -> Repo.all(query) end) do
      [payload | _] -> Map.get(payload || %{}, "lines", [])
      [] -> []
    end
  end

  defp authorized?(tenant, %Actor{} = actor),
    do: Permissions.permitted_in_tenant?(actor, tenant.id, "documents:write")

  defp authorized?(_tenant, _actor), do: false

  defp result({:ok, %{document_id: id, merged: merged} = res}, _upload, _task) do
    {:ok,
     %{
       record_type: Map.get(res, :record_type, "vendor_bill"),
       record_id: id,
       merged: merged
     }}
  end

  defp result({:error, :document_not_awaiting_review}, upload, task),
    do: {:error, {:not_awaiting_review, Status.classify(upload, task).status}}

  defp result({:error, :document_approval_actor_unauthorized}, _upload, _task),
    do: {:error, :forbidden}

  defp result({:error, _reason} = error, _upload, _task), do: error
end
