# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.Graph do
  @moduledoc """
  Deterministic digest of a tenant's covered mutation graph.

  The digest is intentionally built from immutable IDs, causal edges, ordering,
  and the already versioned origin/mutation digests. Display fields and database
  row order cannot affect it.
  """

  alias Backfill.LedgerCI.CanonicalJSON

  @version 2
  @boundary_version 2

  @doc "The active graph digest codec version."
  @spec version() :: pos_integer()
  def version, do: @version

  @doc "The active material-boundary digest codec version."
  @spec boundary_version() :: pos_integer()
  def boundary_version, do: @boundary_version

  @doc "Returns the graph digest for one explicit tenant's groups and mutations."
  @spec digest(Ecto.UUID.t(), [map()], [map()]) :: String.t()
  def digest(tenant_id, groups, mutations)
      when is_binary(tenant_id) and is_list(groups) and is_list(mutations) do
    digest(@version, tenant_id, groups, mutations)
  end

  @doc "Recomputes a graph digest under a recorded codec version."
  @spec digest(1 | 2, Ecto.UUID.t(), [map()], [map()]) :: String.t()
  def digest(version, tenant_id, groups, mutations)
      when version in [1, 2] and is_binary(tenant_id) and is_list(groups) and
             is_list(mutations) do
    Enum.each(groups ++ mutations, fn row ->
      if get(row, :tenant_id) != tenant_id do
        raise ArgumentError, "mutation graph row belongs to another tenant"
      end
    end)

    CanonicalJSON.sha256(%{
      "codec" => "mutation-graph-v#{version}",
      "tenant_id" => tenant_id,
      "groups" =>
        groups
        |> Enum.map(&group_entry(&1, version))
        |> Enum.sort_by(& &1["id"]),
      "mutations" =>
        mutations
        |> Enum.map(&mutation_entry(&1, version))
        |> Enum.sort_by(fn mutation ->
          {
            mutation["mutation_group_id"],
            mutation["group_ordinal"],
            mutation["id"]
          }
        end)
    })
  end

  defp group_entry(group, version) do
    entry = %{
      "id" => get(group, :id),
      "parent_group_id" => get(group, :parent_group_id),
      "root_group_id" => get(group, :root_group_id),
      "origin_digest" => get(group, :origin_digest),
      "status" => get(group, :status),
      "finalized_at" => normalize_utc_timestamp(get(group, :finalized_at))
    }

    if version == 2 do
      Map.merge(entry, %{
        "request_digest_codec_version" => get(group, :request_digest_codec_version),
        "origin_digest_codec_version" => get(group, :origin_digest_codec_version)
      })
    else
      entry
    end
  end

  defp mutation_entry(mutation, version) do
    entry = %{
      "id" => get(mutation, :id),
      "mutation_group_id" => get(mutation, :mutation_group_id),
      "group_ordinal" => get(mutation, :group_ordinal),
      "document_id" => get(mutation, :document_id),
      "document_sequence" => get(mutation, :document_sequence),
      "causation_mutation_id" => get(mutation, :causation_mutation_id),
      "root_mutation_id" => get(mutation, :root_mutation_id),
      "expected_base_version_id" => get(mutation, :expected_base_version_id),
      "result_version_id" => get(mutation, :result_version_id),
      "mutation_digest" => get(mutation, :mutation_digest)
    }

    if version == 2 do
      Map.merge(entry, %{
        "component_digest_codec_version" => get(mutation, :component_digest_codec_version),
        "intent_digest_codec_version" => get(mutation, :intent_digest_codec_version),
        "mutation_digest_codec_version" => get(mutation, :mutation_digest_codec_version)
      })
    else
      entry
    end
  end

  @doc "Returns the immutable digest of the per-document heads at a coverage boundary."
  @spec boundary_digest(Ecto.UUID.t(), [map()]) :: String.t()
  def boundary_digest(tenant_id, anchors) when is_list(anchors) do
    boundary_digest(@boundary_version, tenant_id, anchors)
  end

  @doc "Recomputes a material-boundary digest under a recorded codec version."
  @spec boundary_digest(1 | 2, Ecto.UUID.t(), [map()]) :: String.t()
  def boundary_digest(version, tenant_id, anchors)
      when version in [1, 2] and is_list(anchors) do
    normalized =
      anchors
      |> Enum.map(fn anchor ->
        anchor_tenant_id = get(anchor, :tenant_id)

        if anchor_tenant_id != tenant_id do
          raise ArgumentError, "coverage boundary anchor belongs to another tenant"
        end

        entry = %{
          "document_type" => get(anchor, :document_type),
          "document_id" => get(anchor, :document_id),
          "head_version_id" => get(anchor, :head_version_id),
          "legacy_payload_hash" => get(anchor, :legacy_payload_hash),
          "canonical_content_hash" => get(anchor, :canonical_content_hash)
        }

        if version == 2 do
          Map.merge(entry, %{
            "head_version_sequence" => get(anchor, :head_version_sequence),
            "canonical_content_hash_version" => get(anchor, :canonical_content_hash_version)
          })
        else
          entry
        end
      end)
      |> Enum.sort_by(fn anchor ->
        {anchor["document_type"], anchor["document_id"], anchor["head_version_id"]}
      end)

    CanonicalJSON.sha256(%{
      "codec" => "mutation-coverage-boundary-v#{version}",
      "tenant_id" => tenant_id,
      "anchors" => normalized
    })
  end

  defp get(value, key) when is_map(value) do
    case Map.fetch(value, key) do
      {:ok, result} -> result
      :error -> Map.get(value, Atom.to_string(key))
    end
  end

  defp normalize_utc_timestamp(nil), do: nil

  defp normalize_utc_timestamp(%DateTime{} = timestamp) do
    timestamp
    |> DateTime.shift_zone!("Etc/UTC")
    |> DateTime.to_iso8601()
  end

  defp normalize_utc_timestamp(%NaiveDateTime{} = timestamp) do
    timestamp
    |> DateTime.from_naive!("Etc/UTC")
    |> DateTime.to_iso8601()
  end
end
