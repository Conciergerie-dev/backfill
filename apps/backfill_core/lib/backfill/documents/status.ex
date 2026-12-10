# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.Status do
  @moduledoc "Where a deposited document stands: extraction, review, then the record it became."

  alias Backfill.Domains.Inbox

  @type t :: %{
          status: String.t(),
          record_type: String.t() | nil,
          record_id: String.t() | nil,
          proof: String.t() | nil
        }

  @spec for_upload(map(), map()) :: t()
  def for_upload(tenant, upload) do
    task = Inbox.get_task_for_source!("upload", upload.id, tenant: tenant.id, authorize?: false)
    classify(upload, task)
  end

  @doc "Status of an upload given its review task (nil while extraction runs)."
  @spec classify(map(), map() | nil) :: t()
  def classify(%{status: :failed}, _task), do: result("failed")
  def classify(_upload, nil), do: result("processing")

  def classify(_upload, %{metadata: %{"extraction_failed" => true}}), do: result("failed")

  def classify(_upload, %{status: status}) when status in [:open, :in_progress, :snoozed],
    do: result("awaiting_review")

  def classify(_upload, %{status: :resolved, metadata: metadata}) do
    case get_in(metadata || %{}, ["document_approval_completion", "state"]) do
      %{"document_kind" => kind, "document_id" => id} = state
      when is_binary(kind) and is_binary(id) ->
        %{status: "approved", record_type: kind, record_id: id, proof: proof(kind, state)}

      _no_record ->
        result("dismissed")
    end
  end

  def classify(_upload, _task), do: result("dismissed")

  # The document's own nature; before the marker only invoices could become vendor bills.
  defp proof("vendor_bill", state), do: state["proof"] || "invoice"
  defp proof(_kind, _state), do: nil

  defp result(status), do: %{status: status, record_type: nil, record_id: nil, proof: nil}
end
