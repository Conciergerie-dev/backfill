# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.CanonicalMutation do
  @moduledoc """
  Immutable occurrence of one attempted canonical document mutation.

  Content equality is intentionally not an identity. Per-item event
  idempotency is scoped to the parent `LedgerMutationGroup`, while this row
  preserves the ordered command, expected base, outcome, and causal links.
  """

  use Ash.Resource,
    domain: Backfill.Domains.LedgerCI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, write_actions: []

  @operations [
    :create,
    :patch,
    :replace,
    :correct,
    :void,
    :tombstone,
    :restore,
    :document_type_transition
  ]
  @outcomes [:version_created, :no_op, :quarantined, :rejected]
  @replayability [:replayable, :conflict_required, :unsupported]

  postgres do
    table("canonical_mutations")
    repo(Backfill.Repo)

    references do
      reference(:tenant, on_delete: :delete)
      reference(:mutation_group, ignore?: true)
      reference(:causation_mutation, ignore?: true)
      reference(:root_mutation, ignore?: true)
      reference(:expected_base_version, ignore?: true)
      reference(:result_version, ignore?: true)
    end

    custom_indexes do
      index([:tenant_id, :result_version_id],
        name: "canonical_mutations_result_version_index",
        unique: true,
        where: "result_version_id IS NOT NULL"
      )
    end
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id, writable?: true)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:schema_version, :integer, allow_nil?: false, default: 1)
    attribute(:mutation_group_id, :uuid, allow_nil?: false)
    attribute(:group_ordinal, :integer, allow_nil?: false)
    attribute(:document_type, :string, allow_nil?: false)
    attribute(:document_id, :uuid)
    attribute(:document_sequence, :integer)
    attribute(:target_locator, :map)
    attribute(:target_locator_digest, :string, writable?: false)
    attribute(:operation, :atom, allow_nil?: false, constraints: [one_of: @operations])
    attribute(:expected_base_version_id, :uuid)
    attribute(:expected_base_content_hash, :string)
    attribute(:result_version_id, :uuid)
    attribute(:result_content_hash, :string)
    attribute(:outcome, :atom, allow_nil?: false, constraints: [one_of: @outcomes])
    attribute(:reason_code, :string)
    attribute(:causation_mutation_id, :uuid)
    attribute(:root_mutation_id, :uuid)
    attribute(:command_codec_version, :integer, allow_nil?: false, default: 1)
    attribute(:event_idempotency_scope, :string, allow_nil?: false)
    attribute(:event_idempotency_key_hash, :string, allow_nil?: false)
    attribute(:command, :map, allow_nil?: false)
    attribute(:command_digest, :string, allow_nil?: false, writable?: false)
    attribute(:read_set, :map, allow_nil?: false)
    attribute(:write_set, :map, allow_nil?: false)
    attribute(:read_set_digest, :string, allow_nil?: false, writable?: false)
    attribute(:write_set_digest, :string, allow_nil?: false, writable?: false)

    attribute(:component_digest_codec_version, :integer,
      allow_nil?: false,
      default: 1,
      writable?: false
    )

    attribute(:replayability, :atom, allow_nil?: false, constraints: [one_of: @replayability])
    attribute(:replayability_reason, :string)
    attribute(:intent_digest, :string, allow_nil?: false, writable?: false)

    attribute(:intent_digest_codec_version, :integer,
      allow_nil?: false,
      default: 2,
      writable?: false
    )

    attribute(:mutation_digest, :string, allow_nil?: false, writable?: false)

    attribute(:mutation_digest_codec_version, :integer,
      allow_nil?: false,
      default: 2,
      writable?: false
    )

    attribute(:accepted_at, :utc_datetime_usec, allow_nil?: false)
    create_timestamp(:inserted_at, type: :utc_datetime_usec)
  end

  identities do
    identity(:tenant_mutation_id, [:tenant_id, :id])
    identity(:group_ordinal, [:tenant_id, :mutation_group_id, :group_ordinal])

    identity(:event_idempotency, [
      :tenant_id,
      :mutation_group_id,
      :event_idempotency_scope,
      :event_idempotency_key_hash
    ])

    identity(:document_sequence, [:tenant_id, :document_id, :document_sequence])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to(:mutation_group, Backfill.Resources.LedgerMutationGroup,
      attribute_type: :uuid,
      source_attribute: :mutation_group_id,
      define_attribute?: false
    )

    belongs_to(:causation_mutation, __MODULE__,
      attribute_type: :uuid,
      source_attribute: :causation_mutation_id,
      define_attribute?: false
    )

    belongs_to(:root_mutation, __MODULE__,
      attribute_type: :uuid,
      source_attribute: :root_mutation_id,
      define_attribute?: false
    )

    belongs_to(:expected_base_version, Backfill.Resources.CanonicalVersion,
      attribute_type: :uuid,
      source_attribute: :expected_base_version_id,
      define_attribute?: false
    )

    belongs_to(:result_version, Backfill.Resources.CanonicalVersion,
      attribute_type: :uuid,
      source_attribute: :result_version_id,
      define_attribute?: false
    )
  end

  actions do
    defaults([:read])
  end
end
