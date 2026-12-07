# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.MutationEnvelope do
  @moduledoc """
  Builds the immutable, server-owned attributes for one mutation occurrence.

  The builder keeps the raw event key in memory and puts its domain-tagged hash
  in the envelope. It derives the component, intent, and result digests and
  determines replayability from the registered command codec. Writers persist
  the resulting mutation in the canonical-version transaction.
  """

  alias Backfill.Provenance.Digest
  alias Backfill.Provenance.Replayability

  @required_fields [
    :tenant_id,
    :mutation_group_id,
    :group_ordinal,
    :document_type,
    :operation,
    :outcome,
    :command_codec_version,
    :event_idempotency_scope,
    :event_idempotency_key,
    :command,
    :read_set,
    :write_set,
    :accepted_at
  ]

  @doc "Builds persistence attributes and all server-derived hashes."
  @spec build!(map()) :: map()
  def build!(attrs) when is_map(attrs) do
    Enum.each(@required_fields, fn field ->
      if Map.get(attrs, field) in [nil, ""] do
        raise ArgumentError, "#{field} is required"
      end
    end)

    {event_idempotency_scope, event_idempotency_key_hash} =
      Digest.idempotency(
        Map.fetch!(attrs, :event_idempotency_scope),
        Map.fetch!(attrs, :event_idempotency_key)
      )

    command = Map.fetch!(attrs, :command)
    read_set = Map.fetch!(attrs, :read_set)
    write_set = Map.fetch!(attrs, :write_set)
    command_codec_version = Map.fetch!(attrs, :command_codec_version)

    component_digest_codec_version =
      Map.get(attrs, :component_digest_codec_version, Digest.set_version())

    intent_digest_codec_version =
      Map.get(attrs, :intent_digest_codec_version, Digest.mutation_version())

    mutation_digest_codec_version =
      Map.get(attrs, :mutation_digest_codec_version, Digest.mutation_version())

    {replayability, replayability_reason} = Replayability.classify(command_codec_version, command)

    target_locator_digest =
      case Map.get(attrs, :target_locator) do
        nil ->
          nil

        target_locator ->
          Digest.component(
            "target-locator",
            target_locator,
            8_192,
            component_digest_codec_version
          )
      end

    envelope =
      attrs
      |> Map.delete(:event_idempotency_key)
      |> Map.update(:id, Ecto.UUID.generate(), fn
        nil -> Ecto.UUID.generate()
        id -> id
      end)
      |> Map.put_new(:schema_version, 1)
      |> Map.put(:event_idempotency_scope, event_idempotency_scope)
      |> Map.put(:event_idempotency_key_hash, event_idempotency_key_hash)
      |> Map.put(:target_locator_digest, target_locator_digest)
      |> Map.put(
        :command_digest,
        Digest.component(
          "command",
          command,
          Digest.max_component_bytes(),
          component_digest_codec_version
        )
      )
      |> Map.put(
        :read_set_digest,
        Digest.component(
          "read-set",
          read_set,
          Digest.max_component_bytes(),
          component_digest_codec_version
        )
      )
      |> Map.put(
        :write_set_digest,
        Digest.component(
          "write-set",
          write_set,
          Digest.max_component_bytes(),
          component_digest_codec_version
        )
      )
      |> Map.put(:component_digest_codec_version, component_digest_codec_version)
      |> Map.put(:intent_digest_codec_version, intent_digest_codec_version)
      |> Map.put(:mutation_digest_codec_version, mutation_digest_codec_version)
      |> Map.put(:replayability, replayability)
      |> Map.put(:replayability_reason, replayability_reason)

    intent_digest = Digest.mutation_intent(envelope, intent_digest_codec_version)

    envelope
    |> Map.put(:intent_digest, intent_digest)
    |> then(
      &Map.put(
        &1,
        :mutation_digest,
        Digest.mutation(&1, mutation_digest_codec_version)
      )
    )
  end
end
