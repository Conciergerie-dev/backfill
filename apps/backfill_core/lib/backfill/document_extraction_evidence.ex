# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.DocumentExtractionEvidence do
  @moduledoc """
  Builds and verifies the persisted authority for an extracted-document review.

  The upload and inbox task retain identical copies of the authority. Approval
  re-authenticates both rows and the original extraction result instead of
  trusting mutable LiveView assigns or submitted hidden fields.

  Reviewer corrections saved before approval live under the review draft key,
  outside the authenticated result. They only prefill the review form; approval
  still commits the values the user submits.
  """

  alias Backfill.LedgerCI.CanonicalJSON

  @schema_version 1
  @metadata_key "document_approval_evidence"
  @review_draft_key "review_draft"
  @read_again_failed_key "read_again_failed"
  @task_envelope_keys [
    @metadata_key,
    @review_draft_key,
    @read_again_failed_key,
    "document_approval_completion",
    "upload_id",
    "filename",
    "content_type"
  ]

  @doc "Returns the task/upload metadata key used for approval authority."
  def metadata_key, do: @metadata_key

  @doc "Returns the task metadata key holding saved review corrections."
  def review_draft_key, do: @review_draft_key

  @doc "Fork: task metadata key set when the last re-read failed, the previous values being kept."
  def read_again_failed_key, do: @read_again_failed_key

  @doc "Builds immutable extraction evidence around one structured result."
  def extraction(result, model, schema_digest, document_type_hint \\ nil)
      when is_map(result) and is_binary(model) and is_binary(schema_digest) do
    %{
      "schema_version" => @schema_version,
      "model" => model,
      "model_digest" => CanonicalJSON.sha256(%{"model" => model}),
      "schema_digest" => schema_digest,
      "result_digest" => result_digest(result),
      "document_type_hint" => document_type_hint
    }
  end

  @doc "Builds the task/upload authority from an uploaded file and extraction evidence."
  def approval(upload, _result, extraction_evidence)
      when is_map(extraction_evidence) do
    authority = %{
      "schema_version" => @schema_version,
      "file" => %{
        "upload_id" => upload.id,
        "filename" => upload.filename,
        "content_type" => upload.content_type,
        "byte_size" => upload.byte_size,
        "sha256" => upload.sha256,
        "storage_path_digest" => CanonicalJSON.sha256(%{"storage_path" => upload.storage_path})
      },
      "extraction" => extraction_evidence
    }

    Map.put(authority, "authority_digest", authority_digest(authority))
  end

  @doc "Adds display metadata and authenticated approval evidence to task metadata."
  def task_metadata(upload, result, nil) when is_map(result) do
    result
    |> Map.put("upload_id", upload.id)
    |> Map.put("filename", upload.filename)
    |> Map.put("content_type", upload.content_type)
  end

  def task_metadata(upload, result, extraction_evidence)
      when is_map(result) and is_map(extraction_evidence) do
    authority = approval(upload, result, extraction_evidence)

    upload
    |> task_metadata(result, nil)
    |> Map.put(@metadata_key, authority)
  end

  @doc "Stores the same authority copy on the upload row."
  def upload_metadata(upload, task_metadata) when is_map(task_metadata) do
    case Map.get(task_metadata, @metadata_key) do
      evidence when is_map(evidence) -> Map.put(upload.meta || %{}, @metadata_key, evidence)
      _missing -> upload.meta || %{}
    end
  end

  @doc "Finalizes task identity after the inbox task has been persisted."
  def finalize(task, _upload) do
    metadata = task.metadata || %{}

    case Map.get(metadata, @metadata_key) do
      %{} = authority ->
        authority =
          authority
          |> Map.delete("authority_digest")
          |> Map.put("task", task_identity(task))
          |> then(&Map.put(&1, "authority_digest", authority_digest(&1)))

        {:ok, Map.put(metadata, @metadata_key, authority)}

      _missing ->
        {:error, :document_extraction_evidence_missing}
    end
  end

  @doc "Returns the original extracted result from task metadata."
  def extracted_result(metadata) when is_map(metadata) do
    Map.drop(metadata, @task_envelope_keys)
  end

  @doc "Verifies exact task, upload, file, model/schema, and result evidence."
  def verify(task, upload) do
    task_evidence = Map.get(task.metadata || %{}, @metadata_key)
    upload_evidence = Map.get(upload.meta || %{}, @metadata_key)
    result = extracted_result(task.metadata || %{})

    with true <- task.task_type == :document_review,
         true <- task.source_type == "upload" and task.source_id == upload.id,
         true <- task.tenant_id == upload.tenant_id,
         true <- task.status in [:open, :in_progress, :snoozed, :resolved],
         true <- upload.status == :committed,
         %{} = evidence <- task_evidence,
         true <- evidence == upload_evidence,
         true <- evidence["schema_version"] == @schema_version,
         true <- evidence["authority_digest"] == authority_digest(evidence),
         true <- evidence["task"] == task_identity(task),
         :ok <- verify_file(evidence["file"], upload),
         :ok <- verify_extraction(evidence["extraction"], result) do
      {:ok, %{authority: evidence, result: result}}
    else
      _mismatch -> {:error, :document_approval_evidence_changed}
    end
  end

  @doc "Verifies that the current stored blob still matches the accepted file digest."
  def verify_blob(upload, local_path) when is_binary(local_path) do
    upload_evidence = Map.get(upload.meta || %{}, @metadata_key)

    with %{"file" => file} <- upload_evidence,
         {:ok, stat} <- File.stat(local_path),
         {:ok, bytes} <- File.read(local_path),
         true <- stat.size == file["byte_size"],
         true <- sha256_binary(bytes) == String.downcase(file["sha256"] || "") do
      :ok
    else
      _mismatch -> {:error, :document_approval_file_changed}
    end
  end

  defp verify_file(file, upload) when is_map(file) do
    expected = %{
      "upload_id" => upload.id,
      "filename" => upload.filename,
      "content_type" => upload.content_type,
      "byte_size" => upload.byte_size,
      "sha256" => upload.sha256,
      "storage_path_digest" => CanonicalJSON.sha256(%{"storage_path" => upload.storage_path})
    }

    if file == expected and valid_sha256?(upload.sha256), do: :ok, else: :error
  end

  defp verify_file(_file, _upload), do: :error

  defp verify_extraction(extraction, result) when is_map(extraction) do
    valid? =
      extraction["schema_version"] == @schema_version and
        is_binary(extraction["model"]) and extraction["model"] != "" and
        valid_sha256?(extraction["model_digest"]) and
        valid_sha256?(extraction["schema_digest"]) and
        valid_sha256?(extraction["result_digest"]) and
        extraction["model_digest"] ==
          CanonicalJSON.sha256(%{"model" => extraction["model"]}) and
        result_digest_matches?(result, extraction["result_digest"])

    if valid?, do: :ok, else: :error
  end

  defp verify_extraction(_extraction, _result), do: :error

  # Jason renders some integral floats in exponent form (4000.0 -> "4.0e3"), which
  # JSONB stores as numeric 4000 and returns as an integer. The digest therefore
  # treats an integral float and the equal integer as the same value.
  defp result_digest(result) do
    result
    |> map_numbers(fn
      number when is_float(number) and number == trunc(number) -> trunc(number)
      number -> number
    end)
    |> CanonicalJSON.sha256()
  end

  # Evidence written before `result_digest/1` hashed the raw model result. Accept
  # that digest, including for rows whose exponent-form floats JSONB turned into
  # integers. Check common representations first, then try mixed representations
  # lazily. The original numeric types cannot be recovered from a hash alone; cap
  # the search at 4096 candidates so a large or tampered task cannot hold approval
  # locks indefinitely. Unrecoverable legacy results still fail closed.
  defp result_digest_matches?(result, digest) do
    restored =
      map_numbers(result, fn
        number when is_integer(number) and abs(number) < 1_000_000_000_000_000 ->
          if Jason.encode!(number * 1.0) =~ "e", do: number * 1.0, else: number

        number ->
          number
      end)

    digest == result_digest(result) or
      digest in [CanonicalJSON.sha256(result), CanonicalJSON.sha256(restored)] or
      result
      |> legacy_result_variants()
      |> Stream.take(4096)
      |> Enum.any?(&(CanonicalJSON.sha256(&1) == digest))
  end

  defp legacy_result_variants(value) when is_map(value) do
    value
    |> Enum.sort_by(&elem(&1, 0))
    |> Enum.reduce([%{}], fn {key, nested}, candidates ->
      Stream.flat_map(candidates, fn candidate ->
        Stream.map(legacy_result_variants(nested), &Map.put(candidate, key, &1))
      end)
    end)
  end

  defp legacy_result_variants(value) when is_list(value) do
    value
    |> Enum.reduce([[]], fn nested, candidates ->
      Stream.flat_map(candidates, fn candidate ->
        Stream.map(legacy_result_variants(nested), &[&1 | candidate])
      end)
    end)
    |> Stream.map(&Enum.reverse/1)
  end

  defp legacy_result_variants(value)
       when is_integer(value) and abs(value) < 1_000_000_000_000_000 do
    if Jason.encode!(value * 1.0) =~ "e", do: [value, value * 1.0], else: [value]
  end

  defp legacy_result_variants(value), do: [value]

  defp map_numbers(value, fun) when is_number(value), do: fun.(value)
  defp map_numbers(value, fun) when is_list(value), do: Enum.map(value, &map_numbers(&1, fun))

  defp map_numbers(value, fun) when is_map(value),
    do: Map.new(value, fn {key, nested} -> {key, map_numbers(nested, fun)} end)

  defp map_numbers(value, _fun), do: value

  defp authority_digest(authority) do
    authority
    |> Map.delete("authority_digest")
    |> CanonicalJSON.sha256()
  end

  defp task_identity(task) do
    %{
      "id" => task.id,
      "tenant_id" => task.tenant_id,
      "task_type" => Atom.to_string(task.task_type),
      "source_type" => task.source_type,
      "source_id" => task.source_id,
      "priority" => Atom.to_string(task.priority),
      "title" => task.title,
      "description" => task.description,
      "inserted_at" => datetime(task.inserted_at)
    }
  end

  defp datetime(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp datetime(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp datetime(value), do: value

  defp sha256_binary(bytes) do
    :sha256
    |> :crypto.hash(bytes)
    |> Base.encode16(case: :lower)
  end

  defp valid_sha256?(value) when is_binary(value) do
    String.match?(value, ~r/\A[0-9a-fA-F]{64}\z/)
  end

  defp valid_sha256?(_value), do: false
end
