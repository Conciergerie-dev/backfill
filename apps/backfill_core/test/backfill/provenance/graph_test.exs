# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.GraphTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Graph

  test "is independent of row order and changes when a causal edge changes" do
    tenant_id = Ecto.UUID.generate()
    group_id = Ecto.UUID.generate()
    mutation_1 = Ecto.UUID.generate()
    mutation_2 = Ecto.UUID.generate()

    groups = [
      %{
        id: group_id,
        tenant_id: tenant_id,
        origin_digest: String.duplicate("a", 64),
        request_digest_codec_version: 1,
        origin_digest_codec_version: 1
      }
    ]

    mutations = [
      %{
        id: mutation_1,
        tenant_id: tenant_id,
        mutation_group_id: group_id,
        group_ordinal: 1,
        document_id: Ecto.UUID.generate(),
        document_sequence: 1,
        component_digest_codec_version: 1,
        intent_digest_codec_version: 2,
        mutation_digest_codec_version: 2,
        mutation_digest: String.duplicate("b", 64)
      },
      %{
        id: mutation_2,
        tenant_id: tenant_id,
        mutation_group_id: group_id,
        group_ordinal: 2,
        document_id: Ecto.UUID.generate(),
        document_sequence: 1,
        causation_mutation_id: mutation_1,
        component_digest_codec_version: 1,
        intent_digest_codec_version: 2,
        mutation_digest_codec_version: 2,
        mutation_digest: String.duplicate("c", 64)
      }
    ]

    digest = Graph.digest(tenant_id, groups, mutations)
    assert digest == Graph.digest(tenant_id, Enum.reverse(groups), Enum.reverse(mutations))

    changed = List.update_at(mutations, 1, &Map.put(&1, :causation_mutation_id, nil))
    refute digest == Graph.digest(tenant_id, groups, changed)

    finalized_groups =
      Enum.map(groups, &Map.merge(&1, %{status: :committed, finalized_at: DateTime.utc_now()}))

    refute digest == Graph.digest(tenant_id, finalized_groups, mutations)

    legacy_digest = Graph.digest(1, tenant_id, groups, mutations)
    refute legacy_digest == digest
    assert Graph.version() == 2

    changed_codec = List.update_at(mutations, 0, &Map.put(&1, :mutation_digest_codec_version, 3))
    refute digest == Graph.digest(tenant_id, groups, changed_codec)
    assert legacy_digest == Graph.digest(1, tenant_id, groups, changed_codec)
  end

  test "rejects a cross-tenant graph" do
    assert_raise ArgumentError, ~r/belongs to another tenant/, fn ->
      Graph.digest(
        Ecto.UUID.generate(),
        [%{id: Ecto.UUID.generate(), tenant_id: Ecto.UUID.generate()}],
        [%{id: Ecto.UUID.generate(), tenant_id: Ecto.UUID.generate()}]
      )
    end
  end

  test "normalizes finalized timestamps to UTC across database and application representations" do
    tenant_id = Ecto.UUID.generate()
    finalized_at = ~U[2026-07-19 12:05:00.000000Z]

    group = %{
      id: Ecto.UUID.generate(),
      tenant_id: tenant_id,
      origin_digest: String.duplicate("a", 64),
      status: :committed,
      finalized_at: finalized_at
    }

    naive_group = %{group | finalized_at: DateTime.to_naive(finalized_at)}

    assert Graph.digest(tenant_id, [group], []) == Graph.digest(tenant_id, [naive_group], [])
  end

  test "coverage boundary digest is immutable and ordered by document identity" do
    tenant_id = Ecto.UUID.generate()

    anchors = [
      %{
        tenant_id: tenant_id,
        document_type: "finance.expense",
        document_id: Ecto.UUID.generate(),
        head_version_id: Ecto.UUID.generate(),
        head_version_sequence: 2,
        legacy_payload_hash: "legacy-a",
        canonical_content_hash: String.duplicate("a", 64),
        canonical_content_hash_version: 1
      },
      %{
        tenant_id: tenant_id,
        document_type: "finance.invoice",
        document_id: Ecto.UUID.generate(),
        head_version_id: Ecto.UUID.generate(),
        head_version_sequence: 4,
        legacy_payload_hash: "legacy-b",
        canonical_content_hash: nil,
        canonical_content_hash_version: nil
      }
    ]

    digest = Graph.boundary_digest(tenant_id, anchors)
    assert digest == Graph.boundary_digest(tenant_id, Enum.reverse(anchors))

    changed = List.update_at(anchors, 0, &Map.put(&1, :head_version_id, Ecto.UUID.generate()))
    refute digest == Graph.boundary_digest(tenant_id, changed)

    changed_sequence = List.update_at(anchors, 0, &Map.put(&1, :head_version_sequence, 3))
    refute digest == Graph.boundary_digest(tenant_id, changed_sequence)

    assert Graph.boundary_digest(1, tenant_id, anchors) ==
             Graph.boundary_digest(1, tenant_id, changed_sequence)

    assert Graph.boundary_version() == 2
  end
end
