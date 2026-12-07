# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.NativeDependencyEvidence do
  @moduledoc """
  Attests the native release's authoritative exclusion of executable extensions.

  Existing authenticated command codecs include a selection digest in their
  dependency evidence. Native writes record that selection explicitly, with an
  empty hook set and the `native_only` release policy. No tenant registry,
  deployed source, or executable callback participates in this attestation.
  Historical hook evidence remains validated by `HookExecutionEvidence`.
  """

  alias Backfill.Provenance.Digest

  @spec attest(String.t(), :create | :update, keyword()) :: {:ok, map()}
  def attest(entity_type, action_type, opts \\ [])
      when is_binary(entity_type) and action_type in [:create, :update] do
    selection = %{
      "action_type" => Atom.to_string(action_type),
      "entity_type" => entity_type,
      "event" => "before_save",
      "execution_surface" =>
        opts |> Keyword.get(:execution_surface, :before_save) |> Atom.to_string(),
      "hooks" => [],
      "schema_version" => 1,
      "selection_policy" => "native_only"
    }

    {:ok,
     %{
       "executions" => [],
       "schema_version" => 1,
       "selection" => selection,
       "selection_digest" => Digest.component("hook-selection", selection)
     }}
  end

  @spec reject(map(), String.t()) :: map()
  def reject(evidence, reason) when is_map(evidence) and is_binary(reason),
    do: Map.put(evidence, "not_executed_reason", reason)
end
