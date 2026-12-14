# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Workers.DocumentExtractionWorker do
  @moduledoc """
  Oban worker that extracts structured data from uploaded documents (PDFs, images)
  using AI and creates inbox tasks for user review.
  """

  use Oban.Worker, queue: :ocr, max_attempts: 3, tags: ["ocr"]

  import Ecto.Query

  alias Backfill.DocumentExtractionEvidence
  alias Backfill.DocumentExtractor
  alias Backfill.Domains.Import
  alias Backfill.Domains.Inbox
  alias Backfill.Inbox.TaskGenerator
  alias Backfill.Repo
  alias Backfill.Resources.Inbox.Task
  alias Backfill.Tenants
  alias Backfill.Uploads

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"tenant_id" => tenant_id, "upload_id" => upload_id} = args} = job) do
    Backfill.TenantContext.with(tenant_id, fn ->
      tenant = Tenants.get_tenant!(tenant_id)
      result = perform_extraction(tenant, upload_id, args)
      if gave_up?(result, job), do: reopen_review(tenant, upload_id)
      result
    end)
  end

  defp gave_up?({:cancel, _reason}, _job), do: true
  defp gave_up?({:error, _reason}, job), do: job.attempt >= job.max_attempts
  defp gave_up?(_result, _job), do: false

  # Fork: the retry put the review in progress; without a result it goes back to the reviewer.
  defp reopen_review(tenant, upload_id) do
    task =
      Repo.transaction(fn ->
        Repo.put_tenant(tenant.id)

        Task
        |> where(
          [row],
          row.tenant_id == ^tenant.id and row.source_type == "upload" and
            row.source_id == ^upload_id and row.status == :in_progress
        )
        |> lock("FOR UPDATE")
        |> Repo.one()
        |> reopen_task(tenant)
      end)

    with {:ok, %Task{} = task} <- task do
      Phoenix.PubSub.broadcast(Backfill.PubSub, "inbox:#{tenant.id}", {:inbox_updated, task})
    end
  end

  defp reopen_task(nil, _tenant), do: nil

  defp reopen_task(task, tenant) do
    failed = %{DocumentExtractionEvidence.read_again_failed_key() => true}

    Inbox.update_task!(
      task,
      %{status: :open, metadata: Map.merge(task.metadata || %{}, failed)},
      tenant: tenant.id,
      authorize?: false
    )
  end

  defp perform_extraction(tenant, upload_id, args) do
    tenant_id = tenant.id
    upload = Import.get_upload!(upload_id, tenant: tenant_id)

    case {upload.status, DocumentExtractor.configured?()} do
      {:committed, true} when is_map_key(args, "reread") ->
        reread(tenant, upload, args)

      {:committed, _configured?} ->
        verify_committed_extraction(tenant_id, upload)

      {_uncommitted, true} ->
        extract_uncommitted(tenant, upload, args)

      {_uncommitted, false} ->
        handle_extraction_failure(tenant, upload, :not_configured)
        {:cancel, :not_configured}
    end
  end

  defp verify_committed_extraction(tenant_id, upload) do
    with {:ok, task} when not is_nil(task) <-
           Inbox.get_task_for_source("upload", upload.id,
             tenant: tenant_id,
             authorize?: false
           ),
         {:ok, _verified} <- DocumentExtractionEvidence.verify(task, upload) do
      :ok
    else
      {:ok, nil} -> {:error, :document_extraction_committed_authority_missing}
      {:error, _reason} = error -> error
    end
  end

  # Fork: a review closed since the request keeps the values it was approved with.
  defp reread(tenant, upload, args) do
    case Inbox.get_task_for_source("upload", upload.id, tenant: tenant.id, authorize?: false) do
      {:ok, %{status: status}} when status in [:open, :in_progress] ->
        extract_uncommitted(tenant, upload, args)

      _closed ->
        :ok
    end
  end

  defp extract_uncommitted(tenant, upload, args) do
    tenant_id = tenant.id

    Logger.info("[DocumentExtractionWorker] Extracting document",
      tenant_id: tenant_id,
      upload_id: upload.id
    )

    extraction_opts = [content_type: upload.content_type]

    extraction_opts =
      case args["document_type_hint"] do
        nil -> extraction_opts
        hint -> Keyword.put(extraction_opts, :document_type_hint, hint)
      end

    Uploads.with_blob(upload, fn local_path ->
      case DocumentExtractor.extract_with_evidence(local_path, extraction_opts) do
        {:ok, %{data: extracted_data, evidence: extraction_evidence}} ->
          handle_extraction_success(tenant, upload, extracted_data, extraction_evidence)

        {:error, reason} ->
          handle_extraction_failure(tenant, upload, reason)
      end
    end)
  end

  defp handle_extraction_success(tenant, upload, extracted_data, extraction_evidence) do
    case TaskGenerator.create_from_document_extraction(upload, extracted_data,
           tenant_id: tenant.id,
           extraction_evidence: extraction_evidence
         ) do
      {:ok, task} ->
        commit_extraction!(tenant, upload, task, extracted_data, extraction_evidence)

        Phoenix.PubSub.broadcast(
          Backfill.PubSub,
          "inbox:#{tenant.id}",
          {:task_created, task}
        )

        Logger.info("[DocumentExtractionWorker] Created inbox task #{task.id}",
          tenant_id: tenant.id,
          upload_id: upload.id
        )

        :ok

      {:already_exists, task} ->
        commit_extraction!(tenant, upload, task, extracted_data, extraction_evidence)
        Phoenix.PubSub.broadcast(Backfill.PubSub, "inbox:#{tenant.id}", {:inbox_updated, task})
        :ok

      {:error, _reason} ->
        Logger.error(
          "[DocumentExtractionWorker] Failed to create review task",
          tenant_id: tenant.id,
          upload_id: upload.id
        )

        {:error, :document_review_failed}
    end
  end

  defp commit_extraction!(tenant, upload, task, extracted_data, extraction_evidence) do
    Repo.transaction(fn ->
      Repo.put_tenant(tenant.id)
      # Same lock as the approval: a review approved meanwhile is never rewritten.
      task = Task |> where([row], row.id == ^task.id) |> lock("FOR UPDATE") |> Repo.one!()

      with {:ok, refreshed_task} <-
             TaskGenerator.refresh_document_extraction_task(
               task,
               upload,
               extracted_data,
               extraction_evidence,
               tenant_id: tenant.id
             ),
           {:ok, task_metadata} <- DocumentExtractionEvidence.finalize(refreshed_task, upload),
           {:ok, finalized_task} <-
             Inbox.update_task(refreshed_task, %{metadata: task_metadata},
               tenant: tenant.id,
               authorize?: false
             ) do
        upload_metadata =
          DocumentExtractionEvidence.upload_metadata(upload, finalized_task.metadata || %{})

        committed =
          Import.mark_document_extraction_committed!(upload, %{meta: upload_metadata},
            tenant: tenant.id,
            authorize?: false
          )

        {:ok, committed}
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
    |> Repo.unwrap_transaction()
    |> case do
      {:ok, _upload} -> :ok
      {:error, _reason} -> raise "failed to persist extraction authority"
    end
  end

  # Fork: a failed re-read leaves the previous extraction in place, still approvable.
  defp handle_extraction_failure(tenant, %{status: :committed} = upload, reason) do
    Logger.error("[DocumentExtractionWorker] Re-read failed for upload #{upload.id}",
      tenant_id: tenant.id,
      upload_id: upload.id
    )

    {:error, reason}
  end

  defp handle_extraction_failure(tenant, upload, reason) do
    user_error = extraction_user_error(reason)
    failure_metadata = extraction_failure_metadata(user_error, reason)

    Logger.error(
      "[DocumentExtractionWorker] Extraction failed for upload #{upload.id}",
      tenant_id: tenant.id,
      upload_id: upload.id
    )

    # Fork: merge so a deposited document keeps its external reference after a failure.
    Import.mark_upload_failed!(upload, %{meta: Map.merge(upload.meta || %{}, failure_metadata)},
      tenant: tenant.id
    )

    failed_data =
      %{
        "document_type" => "unknown",
        "extraction_failed" => true
      }
      |> Map.merge(failure_metadata)

    case TaskGenerator.create_from_document_extraction(upload, failed_data, tenant_id: tenant.id) do
      {:ok, task} ->
        Phoenix.PubSub.broadcast(
          Backfill.PubSub,
          "inbox:#{tenant.id}",
          {:task_created, task}
        )

      _ ->
        :ok
    end

    if reason == :not_configured, do: {:cancel, :not_configured}, else: {:error, reason}
  end

  defp extraction_user_error(:not_configured) do
    "Document scanning is unavailable because the AI provider is not configured. You can enter the document manually."
  end

  defp extraction_user_error({:api_error, 404, %{"error" => %{"type" => "not_found_error"}}}) do
    "AI extraction service configuration is invalid. The engineering team has been notified."
  end

  defp extraction_user_error({:api_error, _status, _body}) do
    "AI extraction service returned an error. Please retry later."
  end

  defp extraction_user_error({:network_error, _reason}) do
    "AI extraction service could not be reached. Please retry later."
  end

  defp extraction_user_error(:no_tool_use_response) do
    "AI extraction did not return structured data. Please retry or enter the document manually."
  end

  defp extraction_user_error(_reason) do
    "Could not extract data from this document. Please retry or enter the document manually."
  end

  defp extraction_failure_metadata(user_error, reason) do
    diagnostic =
      case reason do
        {:api_error, status, details} ->
          %{
            "category" => "provider_error",
            "status" => status,
            "type" => get_in(details, ["error", "type"])
          }
          |> Map.put("request_id", details["request_id"])

        {:network_error, _} ->
          %{"category" => "provider_unavailable"}

        {:rate_limited, _} ->
          %{"category" => "rate_limited"}

        category when category in [:not_configured, :no_tool_use_response, :invalid_response] ->
          %{"category" => Atom.to_string(category)}

        _ ->
          %{"category" => "extraction_failed"}
      end

    %{
      "error" => user_error,
      "technical_error" => diagnostic["category"],
      "provider_status" => diagnostic["status"],
      "provider_error_type" => diagnostic["type"],
      "provider_request_id" => diagnostic["request_id"]
    }
    |> Map.reject(fn {_key, value} -> is_nil(value) end)
  end
end
