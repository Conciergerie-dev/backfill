# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.LedgerCI.DriftClassifier do
  @moduledoc """
  Pure classification of actual ledger output against a current-manifest replay.

  Pre-manifest output is legacy drift. A manifest-backed difference is explained
  only when the two valid manifests differ in a tracked config, code, or clock
  component. Same-manifest output differences and malformed manifest evidence
  are alarms, never ordinary report lines.
  """

  alias Backfill.LedgerCI.CanonicalJSON

  @component_hashes [
    config: :config_hash,
    code: :code_hash,
    clock: :clock_hash
  ]
  @hash_regex ~r/\A[0-9a-f]{64}\z/

  @type classification :: :legacy | :explained | :no_drift

  @doc "Classifies one document/policy drift observation."
  @spec classify(map()) :: {:ok, map()} | {:error, map()}
  def classify(item) when is_map(item) do
    actual_manifest = get(item, :actual_manifest)
    replay_manifest = get(item, :replay_manifest)
    actual_hash = get(item, :actual_semantic_hash)
    replay_hash = get(item, :replay_semantic_hash)
    line_diff = get(item, :line_diff)
    subject = subject(item)

    with :ok <- validate_semantic_hashes(actual_hash, replay_hash, subject),
         :ok <- validate_line_diff(line_diff, subject),
         {:ok, replay} <- validate_manifest(replay_manifest, :replay, subject) do
      classify_actual(actual_manifest, replay, actual_hash, replay_hash, line_diff, subject)
    end
  end

  def classify(_item),
    do: {:error, alarm(:invalid_drift_item, %{}, %{reason: :expected_map})}

  defp classify_actual(nil, replay, actual_hash, replay_hash, line_diff, subject) do
    if actual_hash == replay_hash do
      {:ok,
       result(:no_drift, subject, actual_hash, replay_hash,
         actual_manifest_hash: nil,
         replay_manifest_hash: replay.composite_hash,
         changed_components: [],
         output_changed: false
       )}
    else
      {:ok,
       result(:legacy, subject, actual_hash, replay_hash,
         actual_manifest_hash: nil,
         replay_manifest_hash: replay.composite_hash,
         changed_components: [],
         line_diff: line_diff,
         output_changed: true
       )}
    end
  end

  defp classify_actual(actual_manifest, replay, actual_hash, replay_hash, line_diff, subject) do
    with {:ok, actual} <- validate_manifest(actual_manifest, :actual, subject) do
      classify_valid_manifests(actual, replay, actual_hash, replay_hash, line_diff, subject)
    end
  end

  defp classify_valid_manifests(
         actual,
         replay,
         actual_hash,
         replay_hash,
         line_diff,
         subject
       ) do
    changed_components = changed_components(actual, replay)
    output_changed? = actual_hash != replay_hash

    cond do
      not output_changed? ->
        {:ok,
         result(:no_drift, subject, actual_hash, replay_hash,
           actual_manifest_hash: actual.composite_hash,
           replay_manifest_hash: replay.composite_hash,
           changed_components: changed_components,
           output_changed: false
         )}

      actual.composite_hash == replay.composite_hash ->
        {:error,
         alarm(:unexplained_drift, subject, %{
           actual_semantic_hash: actual_hash,
           replay_semantic_hash: replay_hash,
           manifest_hash: actual.composite_hash
         })}

      changed_components == [] ->
        {:error,
         alarm(:unexplained_manifest_change, subject, %{
           actual_manifest_hash: actual.composite_hash,
           replay_manifest_hash: replay.composite_hash
         })}

      true ->
        {:ok,
         result(:explained, subject, actual_hash, replay_hash,
           actual_manifest_hash: actual.composite_hash,
           replay_manifest_hash: replay.composite_hash,
           changed_components: changed_components,
           line_diff: line_diff,
           output_changed: true
         )}
    end
  end

  defp validate_semantic_hashes(actual, replay, subject) do
    if valid_hash?(actual) and valid_hash?(replay) do
      :ok
    else
      {:error,
       alarm(:invalid_semantic_hash, subject, %{
         actual_semantic_hash: actual,
         replay_semantic_hash: replay
       })}
    end
  end

  defp validate_line_diff(nil, _subject), do: :ok
  defp validate_line_diff(line_diff, _subject) when is_map(line_diff), do: :ok

  defp validate_line_diff(_line_diff, subject),
    do: {:error, alarm(:invalid_line_diff, subject, %{reason: :expected_map})}

  defp validate_manifest(nil, side, subject),
    do: {:error, alarm(:missing_manifest, subject, %{side: side})}

  defp validate_manifest(manifest, side, subject) when is_map(manifest) do
    schema_version = get(manifest, :schema_version)
    config_hash = get(manifest, :config_hash)
    code_hash = get(manifest, :code_hash)
    clock_hash = get(manifest, :clock_hash)
    composite_hash = get(manifest, :composite_hash)

    expected_composite =
      if is_integer(schema_version) and schema_version > 0 and valid_hash?(config_hash) and
           valid_hash?(code_hash) and valid_hash?(clock_hash) do
        CanonicalJSON.sha256(%{
          "schema_version" => schema_version,
          "config_hash" => config_hash,
          "code_hash" => code_hash,
          "clock_hash" => clock_hash
        })
      end

    if valid_hash?(composite_hash) and composite_hash == expected_composite do
      {:ok,
       %{
         schema_version: schema_version,
         config_hash: config_hash,
         code_hash: code_hash,
         clock_hash: clock_hash,
         composite_hash: composite_hash
       }}
    else
      {:error,
       alarm(:broken_manifest, subject, %{
         side: side,
         schema_version: schema_version,
         composite_hash: composite_hash
       })}
    end
  end

  defp validate_manifest(_manifest, side, subject),
    do: {:error, alarm(:broken_manifest, subject, %{side: side})}

  defp changed_components(actual, replay) do
    Enum.flat_map(@component_hashes, fn {component, hash_field} ->
      if Map.fetch!(actual, hash_field) == Map.fetch!(replay, hash_field),
        do: [],
        else: [component]
    end)
  end

  defp result(classification, subject, actual_hash, replay_hash, details) do
    subject
    |> Map.merge(Map.new(details))
    |> Map.merge(%{
      classification: classification,
      actual_semantic_hash: actual_hash,
      replay_semantic_hash: replay_hash
    })
  end

  defp alarm(code, subject, details) do
    subject
    |> Map.merge(details)
    |> Map.put(:code, code)
    |> Map.put(:severity, :alarm)
  end

  defp subject(item) do
    %{
      document_id: get(item, :document_id) || get(item, :canonical_document_id),
      document_version_id:
        get(item, :document_version_id) || get(item, :canonical_document_version_id),
      policy_id: get(item, :policy_id)
    }
  end

  defp valid_hash?(value), do: is_binary(value) and Regex.match?(@hash_regex, value)

  defp get(%_{} = struct, key), do: Map.get(struct, key)
  defp get(map, key) when is_map(map), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
end
