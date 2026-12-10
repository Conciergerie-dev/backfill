# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentReviewFixtures do
  @moduledoc false

  alias Backfill.DocumentExtractionEvidence
  alias Backfill.Domains.{Import, Inbox}
  alias Backfill.Inbox.TaskGenerator

  @doc "An extracted upload and its open document-review task, as the extraction worker leaves them."
  def document_task!(tenant, extracted, opts \\ []) do
    bytes = "document-review-fixture-#{System.unique_integer([:positive])}"
    path = Path.join(System.tmp_dir!(), "document-review-#{Ecto.UUID.generate()}.pdf")
    File.write!(path, bytes)
    ExUnit.Callbacks.on_exit(fn -> File.rm(path) end)

    upload =
      Import.create_upload!(
        %{
          tenant_id: tenant.id,
          filename: Keyword.get(opts, :filename, "review.pdf"),
          content_type: "application/pdf",
          meta: Keyword.get(opts, :meta, %{})
        },
        tenant: tenant.id
      )

    upload =
      Import.mark_upload_uploaded!(
        upload,
        %{
          storage_path: path,
          byte_size: byte_size(bytes),
          sha256: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
        },
        tenant: tenant.id
      )

    extraction =
      DocumentExtractionEvidence.extraction(
        extracted,
        "test-document-model",
        String.duplicate("d", 64)
      )

    {:ok, task} =
      TaskGenerator.create_from_document_extraction(upload, extracted,
        tenant_id: tenant.id,
        extraction_evidence: extraction
      )

    {:ok, metadata} = DocumentExtractionEvidence.finalize(task, upload)

    {:ok, task} =
      Inbox.update_task(task, %{metadata: metadata}, tenant: tenant.id, authorize?: false)

    upload_metadata = DocumentExtractionEvidence.upload_metadata(upload, task.metadata)

    upload =
      Import.mark_document_extraction_committed!(upload, %{meta: upload_metadata},
        tenant: tenant.id,
        authorize?: false
      )

    {task, upload}
  end
end
