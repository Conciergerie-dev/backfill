# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.DriftReport do
  @moduledoc """
  Deterministic aggregation of drift classifications.

  Any alarm prevents a normal report from being returned. This keeps
  same-manifest divergence on the incident path rather than allowing it to be
  presented as an ordinary, downloadable drift explanation.
  """

  alias Backfill.LedgerCI.{CanonicalJSON, DriftClassifier}

  require Logger

  @alarm_event [:backfill, :ledger_ci, :drift, :alarm]

  @doc "Builds a content-addressed normal report or returns an alarm bundle."
  @spec build([map()]) :: {:ok, map()} | {:error, map()}
  def build(items) when is_list(items) do
    {classifications, alarms} =
      items
      |> Enum.map(&DriftClassifier.classify/1)
      |> Enum.reduce({[], []}, fn
        {:ok, classification}, {classified, alarms} ->
          {[classification | classified], alarms}

        {:error, alarm}, {classified, alarms} ->
          {classified, [alarm | alarms]}
      end)

    classifications = stable_sort(classifications)
    alarms = stable_sort(alarms)

    if alarms == [] do
      body = normal_report(classifications)
      {:ok, Map.put(body, :report_hash, CanonicalJSON.sha256(body))}
    else
      emit_unexplained_alarm(alarms)

      {:error,
       %{
         schema_version: 1,
         status: :alarm,
         report_hash: nil,
         alarms: alarms,
         safe_classifications: classifications
       }}
    end
  end

  def build(_items), do: raise(ArgumentError, "drift report items must be a list")

  @doc "Renders a deterministic attachment payload for a normal report or alarm bundle."
  @spec render_download([map()]) :: map()
  def render_download(items) when is_list(items) do
    report =
      case build(items) do
        {:ok, report} -> report
        {:error, alarm_bundle} -> alarm_bundle
      end

    body = CanonicalJSON.encode!(report)
    content_hash = CanonicalJSON.sha256(report)

    %{
      body: body,
      content_hash: "sha256:" <> content_hash,
      content_type: "application/json",
      filename: "ledgerci-drift-#{content_hash}.json",
      status: report.status
    }
  end

  defp normal_report(classifications) do
    %{
      schema_version: 1,
      status: :reported,
      summary: %{
        total: length(classifications),
        legacy: count(classifications, :legacy),
        explained: count(classifications, :explained),
        no_drift: count(classifications, :no_drift)
      },
      legacy: select(classifications, :legacy),
      explained: select(classifications, :explained),
      no_drift: select(classifications, :no_drift)
    }
  end

  defp count(classifications, kind),
    do: Enum.count(classifications, &(&1.classification == kind))

  defp select(classifications, kind),
    do: Enum.filter(classifications, &(&1.classification == kind))

  defp stable_sort(values), do: Enum.sort_by(values, &CanonicalJSON.encode!/1)

  defp emit_unexplained_alarm(alarms) do
    unexplained = Enum.filter(alarms, &(&1.code == :unexplained_drift))

    if unexplained != [] do
      Logger.error(
        "LedgerCI unexplained drift alarm count=#{length(unexplained)}",
        reason: "unexplained_drift",
        mode: "ledgerci_drift_alarm"
      )

      :telemetry.execute(
        @alarm_event,
        %{count: length(unexplained)},
        %{alarm_codes: ["unexplained_drift"]}
      )
    end
  end
end
