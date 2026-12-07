# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.DigestTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.Digest

  test "group origin distinguishes events even when their business content is equal" do
    base = %{
      id: "6f902848-7e9d-4576-a230-1078ae6ea237",
      tenant_id: "c66d7a20-47ab-4292-a248-e5e765cce2d4",
      schema_version: 1,
      group_kind: :connector,
      initiator_kind: :provider,
      executor_kind: :connector,
      executor_version: "1.0.0",
      executor_digest: String.duplicate("a", 64),
      idempotency_scope: "connector-run",
      idempotency_key_hash: String.duplicate("b", 64),
      accepted_at: ~U[2026-07-19 12:00:00.000000Z]
    }

    refute Digest.group_origin(base) ==
             Digest.group_origin(%{base | idempotency_key_hash: String.duplicate("c", 64)})

    stable_request = Digest.group_request(base)

    assert stable_request ==
             Digest.group_request(
               Map.merge(base, %{
                 id: Ecto.UUID.generate(),
                 accepted_at: DateTime.utc_now(),
                 correlation_id: "retry-trace"
               })
             )

    assert {"connector-run", key_hash} = Digest.idempotency(" Connector-Run ", " job-1 ")
    assert key_hash =~ ~r/^[0-9a-f]{64}$/
  end

  test "component and mutation digests are map-order stable and version tagged" do
    assert Digest.component("command", %{b: 2, a: Decimal.new("1.00")}) ==
             Digest.component("command", %{"a" => Decimal.new("1"), "b" => 2})

    mutation = %{
      id: Ecto.UUID.generate(),
      tenant_id: Ecto.UUID.generate(),
      mutation_group_id: Ecto.UUID.generate(),
      group_ordinal: 1,
      document_type: "finance.expense",
      document_id: Ecto.UUID.generate(),
      document_sequence: 1,
      operation: :create,
      outcome: :version_created,
      event_idempotency_scope: "connector-item",
      event_idempotency_key_hash: String.duplicate("d", 64),
      command_digest: Digest.component("command", %{"op" => "create"}),
      read_set_digest: Digest.component("read-set", %{}),
      write_set_digest: Digest.component("write-set", %{"amount" => "125"}),
      accepted_at: ~U[2026-07-19 12:00:00.000000Z]
    }

    intent_digest = Digest.mutation_intent(mutation)
    assert intent_digest =~ ~r/^[0-9a-f]{64}$/
    assert Digest.mutation(Map.put(mutation, :intent_digest, intent_digest)) =~ ~r/^[0-9a-f]{64}$/
    assert Digest.group_version() == 1
    assert Digest.mutation_version() == 2
    assert Digest.set_version() == 1
  end

  test "historical mutation codecs remain explicitly addressable" do
    mutation = %{
      id: Ecto.UUID.generate(),
      tenant_id: Ecto.UUID.generate(),
      schema_version: 1,
      mutation_group_id: Ecto.UUID.generate(),
      group_ordinal: 1,
      document_type: "finance.expense",
      operation: :create,
      outcome: :rejected,
      command_codec_version: 1,
      event_idempotency_scope: "system-item",
      event_idempotency_key_hash: String.duplicate("d", 64),
      command_digest: Digest.component("command", %{"op" => "create"}),
      read_set_digest: Digest.component("read-set", %{}),
      write_set_digest: Digest.component("write-set", %{}),
      accepted_at: ~U[2026-07-19 12:00:00.000000Z]
    }

    v1_intent = Digest.mutation_intent(mutation, 1)
    v2_intent = Digest.mutation_intent(mutation, 2)

    assert v1_intent == Digest.mutation_intent(%{mutation | group_ordinal: 2}, 1)
    refute v2_intent == Digest.mutation_intent(%{mutation | group_ordinal: 2}, 2)
    assert v2_intent == Digest.mutation_intent(mutation)

    refute Digest.mutation(Map.put(mutation, :intent_digest, v1_intent), 1) ==
             Digest.mutation(Map.put(mutation, :intent_digest, v2_intent), 2)

    assert Digest.component("command", %{"op" => "create"}) ==
             Digest.component("command", %{"op" => "create"}, 262_144, 1)

    assert_raise ArgumentError, ~r/unsupported component digest codec version/, fn ->
      Digest.component("command", %{}, 262_144, 2)
    end

    assert_raise ArgumentError, ~r/unsupported mutation intent digest codec version/, fn ->
      Digest.mutation_intent(mutation, 3)
    end

    assert_raise ArgumentError, ~r/unsupported mutation digest codec version/, fn ->
      Digest.mutation(mutation, 3)
    end
  end
end
