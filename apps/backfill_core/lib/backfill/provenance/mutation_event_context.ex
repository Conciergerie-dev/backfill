# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.MutationEventContext do
  @moduledoc """
  Trusted, host-authored identity for one item inside a mutation group.

  The raw event key and expected-base assertion are carried beside canonical
  payload data and are never deserialized from it. A deterministic ordinal lets
  a connector sync or import append many items to one open group while retries
  still converge on the original item effect.
  """

  alias Backfill.Provenance.MutationContext

  @enforce_keys [
    :event_idempotency_scope,
    :event_idempotency_key,
    :group_ordinal,
    :accepted_at
  ]
  defstruct @enforce_keys ++
              [
                :expected_base_version_id,
                :expected_base_content_hash,
                :causation_mutation_id,
                :root_mutation_id
              ]

  @opaque t :: %__MODULE__{}

  @doc "Verifies that an event was accepted against the same document version and content."
  def validate_base(expected, event) do
    if expected.version_id == event.expected_base_version_id and
         expected.content_hash == event.expected_base_content_hash do
      :ok
    else
      {:error, :stale_expected_base}
    end
  end

  @doc "Builds one trusted item context for a previously constructed group context."
  @spec new!(MutationContext.t(), keyword()) :: t()
  def new!(%MutationContext{} = group_context, opts) do
    expected_base_version_id = Keyword.get(opts, :expected_base_version_id)
    expected_base_content_hash = Keyword.get(opts, :expected_base_content_hash)
    group_ordinal = Keyword.fetch!(opts, :group_ordinal)

    if is_nil(expected_base_version_id) != is_nil(expected_base_content_hash) do
      raise ArgumentError, "expected base version id and content hash must be provided together"
    end

    if not is_integer(group_ordinal) or group_ordinal < 1 do
      raise ArgumentError, "group ordinal must be a positive integer"
    end

    struct!(__MODULE__, %{
      event_idempotency_scope:
        Keyword.get(
          opts,
          :event_idempotency_scope,
          "#{group_context.idempotency_scope}:expense"
        ),
      event_idempotency_key: Keyword.fetch!(opts, :event_idempotency_key),
      group_ordinal: group_ordinal,
      expected_base_version_id: expected_base_version_id,
      expected_base_content_hash: expected_base_content_hash,
      causation_mutation_id: Keyword.get(opts, :causation_mutation_id),
      root_mutation_id: Keyword.get(opts, :root_mutation_id),
      accepted_at: Keyword.get(opts, :accepted_at, DateTime.utc_now())
    })
  end
end
