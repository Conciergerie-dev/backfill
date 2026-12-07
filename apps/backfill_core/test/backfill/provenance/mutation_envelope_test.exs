# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.MutationEnvelopeTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.MutationEnvelope

  test "stores only hashed event identity and derives stable intent separately from outcome" do
    attrs = %{
      tenant_id: Ecto.UUID.generate(),
      mutation_group_id: Ecto.UUID.generate(),
      group_ordinal: 1,
      document_type: "finance.expense",
      document_id: Ecto.UUID.generate(),
      document_sequence: 2,
      operation: :patch,
      outcome: :no_op,
      expected_base_version_id: Ecto.UUID.generate(),
      expected_base_content_hash: String.duplicate("a", 64),
      command_codec_version: 1,
      event_idempotency_scope: " Connector-Item ",
      event_idempotency_key: "provider-item-1",
      command: %{"fields" => %{"memo" => "corrected"}},
      read_set: %{"paths" => ["/memo"]},
      write_set: %{"paths" => ["/memo"]},
      accepted_at: ~U[2026-07-19 12:00:00.000000Z]
    }

    envelope = MutationEnvelope.build!(attrs)

    refute Map.has_key?(envelope, :event_idempotency_key)
    assert envelope.event_idempotency_scope == "connector-item"
    assert envelope.event_idempotency_key_hash =~ ~r/^[0-9a-f]{64}$/
    assert envelope.component_digest_codec_version == 1
    assert envelope.intent_digest_codec_version == 2
    assert envelope.mutation_digest_codec_version == 2
    assert envelope.intent_digest =~ ~r/^[0-9a-f]{64}$/
    assert envelope.mutation_digest =~ ~r/^[0-9a-f]{64}$/
    assert envelope.component_digest_codec_version == 1
    assert envelope.intent_digest_codec_version == 2
    assert envelope.mutation_digest_codec_version == 2
    assert envelope.replayability == :unsupported
    assert envelope.replayability_reason == "command_codec_not_registered"

    changed_outcome =
      attrs
      |> Map.put(:outcome, :rejected)
      |> Map.put(:reason_code, "stale_base")
      |> MutationEnvelope.build!()

    assert changed_outcome.intent_digest == envelope.intent_digest
    refute changed_outcome.mutation_digest == envelope.mutation_digest

    changed_ordinal =
      attrs
      |> Map.put(:group_ordinal, 99)
      |> MutationEnvelope.build!()

    refute changed_ordinal.intent_digest == envelope.intent_digest

    generated_sequence_change =
      attrs
      |> Map.put(:document_sequence, 42)
      |> MutationEnvelope.build!()

    assert generated_sequence_change.intent_digest == envelope.intent_digest
    refute generated_sequence_change.mutation_digest == envelope.mutation_digest
  end

  test "rebuilds historical rows with their recorded digest codecs" do
    attrs = %{
      id: Ecto.UUID.generate(),
      tenant_id: Ecto.UUID.generate(),
      mutation_group_id: Ecto.UUID.generate(),
      group_ordinal: 1,
      document_type: "finance.expense",
      operation: :create,
      outcome: :rejected,
      command_codec_version: 1,
      event_idempotency_scope: "system-item",
      event_idempotency_key: "historical-item",
      command: %{"op" => "create"},
      read_set: %{},
      write_set: %{},
      accepted_at: ~U[2026-07-19 12:00:00.000000Z],
      component_digest_codec_version: 1,
      intent_digest_codec_version: 1,
      mutation_digest_codec_version: 1
    }

    historical = MutationEnvelope.build!(attrs)
    rebuilt = MutationEnvelope.build!(attrs)

    assert historical.component_digest_codec_version == 1
    assert historical.intent_digest_codec_version == 1
    assert historical.mutation_digest_codec_version == 1
    assert rebuilt.intent_digest == historical.intent_digest
    assert rebuilt.mutation_digest == historical.mutation_digest

    current =
      attrs
      |> Map.delete(:intent_digest_codec_version)
      |> Map.delete(:mutation_digest_codec_version)
      |> MutationEnvelope.build!()

    refute current.intent_digest == historical.intent_digest
    refute current.mutation_digest == historical.mutation_digest
  end
end
