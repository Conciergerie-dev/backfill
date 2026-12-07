# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Quarantine.Guidance do
  @moduledoc """
  User-facing taxonomy and guidance for quarantined workflow records.
  """

  @reason_guidance %{
    "invalid_payload" => %{
      explanation:
        "This record is missing required information or contains values Backfill cannot post as-is.",
      suggested_action:
        "Fix the highlighted fields and resubmit, or correct the record in the source system and re-sync."
    },
    "persistence_failed" => %{
      explanation:
        "Backfill processed this record but could not save the result. This can happen during a temporary service or database issue."
    },
    "processing_error" => %{
      explanation:
        "Backfill could not finish processing this record. The source data was held so it can be reviewed instead of being skipped."
    },
    "import_failed" => %{
      explanation: "Backfill could not import this record from the source system.",
      suggested_action:
        "Correct the record in the source system and re-run the import. Automatic retry is not available for imports."
    },
    "late_data" => %{
      suggested_action:
        "Review the posted version of this document. If it is correct, resolve this item; if the held data should apply, adjust the document manually."
    },
    "ingestion_failed" => %{
      explanation:
        "Backfill received this provider record but could not turn it into a ledger-ready document."
    },
    "handler_error" => %{
      explanation: "An extension received this event but failed while handling it.",
      suggested_action:
        "The extension that handles this event failed. Retry is not available; check the extension's configuration."
    }
  }

  @doc """
  Returns the short category label used in quarantine inbox task titles.
  """
  def category(workflow, reason) do
    cond do
      normalize_reason(reason) == "late_data" ->
        "Posting held"

      workflow == "extension_event" ->
        "Extension error"

      starts_with?(workflow, "import.") ->
        "Import error"

      starts_with?(workflow, "inbound.") ->
        "Import error"

      starts_with?(workflow, "policy_engine.") ->
        "Posting held"

      provider_workflow?(workflow) ->
        "Sync error"

      true ->
        "Processing error"
    end
  end

  @doc """
  Returns a short explanation for a quarantine reason.
  """
  def explanation(reason, details \\ %{}) do
    case normalize_reason(reason) do
      "late_data" ->
        late_data_explanation(details)

      reason_key ->
        get_in(@reason_guidance, [reason_key, :explanation]) || fallback_explanation(reason)
    end
  end

  @doc """
  Returns one concrete next step for the user.
  """
  def suggested_action(workflow, reason, retryable?) do
    case normalize_reason(reason) do
      "persistence_failed" ->
        retry_suggested_action(retryable?)

      "processing_error" ->
        retry_suggested_action(retryable?)

      "ingestion_failed" ->
        retry_suggested_action(retryable?)

      reason_key ->
        get_in(@reason_guidance, [reason_key, :suggested_action]) ||
          fallback_suggested_action(workflow, retryable?)
    end
  end

  defp late_data_explanation(details) do
    incoming_recorded_at = details_value(details, :incoming_recorded_at)
    latest_recorded_at = details_value(details, :latest_recorded_at)

    case {format_recorded_at(incoming_recorded_at), format_recorded_at(latest_recorded_at)} do
      {incoming, latest} when is_binary(incoming) and is_binary(latest) ->
        "An older version of this document recorded at #{incoming} arrived after a newer version recorded at #{latest} was already posted to your ledger. The older version was held so it would not overwrite posted entries."

      _ ->
        "An older version of this document arrived after a newer version was already posted to your ledger. The older version was held so it would not overwrite posted entries."
    end
  end

  defp retry_suggested_action(true) do
    "Retry this item. If it fails again, review the source record and contact support with the quarantine ID."
  end

  defp retry_suggested_action(_retryable?) do
    "Review the details and contact support with the quarantine ID. Automatic retry is not available for this item."
  end

  defp fallback_explanation(reason) do
    "Backfill could not finish processing this item because of #{humanize_reason(reason)}. Review the details before resolving it."
  end

  defp fallback_suggested_action(_workflow, true) do
    "Retry this item. If it fails again, review the details and contact support with the quarantine ID."
  end

  defp fallback_suggested_action(_workflow, _retryable?) do
    "Review the details and contact support with the quarantine ID. Automatic retry is not available for this item."
  end

  defp provider_workflow?(workflow) when is_binary(workflow) do
    case String.split(workflow, ".", parts: 2) do
      [provider, document_type] when provider != "" and document_type != "" -> true
      _ -> false
    end
  end

  defp provider_workflow?(_workflow), do: false

  defp starts_with?(workflow, prefix) when is_binary(workflow),
    do: String.starts_with?(workflow, prefix)

  defp starts_with?(_workflow, _prefix), do: false

  defp details_value(details, key) when is_map(details) do
    Map.get(details, key) || Map.get(details, Atom.to_string(key))
  end

  defp details_value(_details, _key), do: nil

  defp format_recorded_at(nil), do: nil
  defp format_recorded_at(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp format_recorded_at(%NaiveDateTime{} = value), do: NaiveDateTime.to_iso8601(value)
  defp format_recorded_at(%Date{} = value), do: Date.to_iso8601(value)
  defp format_recorded_at(value) when is_binary(value) and value != "", do: value
  defp format_recorded_at(_value), do: nil

  defp normalize_reason(reason) when is_binary(reason), do: reason
  defp normalize_reason(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp normalize_reason(reason), do: inspect(reason)

  defp humanize_reason(nil), do: "an unknown error"

  defp humanize_reason(reason) when is_binary(reason) do
    reason
    |> String.replace("_", " ")
    |> String.downcase()
  end

  defp humanize_reason(reason) when is_atom(reason),
    do: reason |> Atom.to_string() |> humanize_reason()

  defp humanize_reason(_reason), do: "an unexpected error"
end
