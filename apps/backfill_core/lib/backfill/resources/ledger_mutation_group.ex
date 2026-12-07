# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.LedgerMutationGroup do
  @moduledoc """
  Trusted identity for one logical operation that may mutate many documents.

  Origin fields are server-authored and immutable. The only supported update is
  finalization from `open` to a terminal status.
  """

  use Ash.Resource,
    domain: Backfill.Domains.LedgerCI,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, write_actions: []

  @group_kinds [
    :ui,
    :api,
    :mcp,
    :import,
    :connector,
    :webhook,
    :extension,
    :system,
    :repair
  ]
  @statuses [:open, :committed, :partial, :failed]

  postgres do
    table("ledger_mutation_groups")
    repo(Backfill.Repo)

    references do
      reference(:tenant, on_delete: :delete)
      reference(:parent_group, ignore?: true)
      reference(:root_group, ignore?: true)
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
    attribute(:group_kind, :atom, allow_nil?: false, constraints: [one_of: @group_kinds])
    attribute(:status, :atom, allow_nil?: false, default: :open, constraints: [one_of: @statuses])

    attribute(:initiator_kind, :atom,
      allow_nil?: false,
      constraints: [one_of: [:user, :api_client, :provider, :system]]
    )

    attribute(:initiator_id, :string)
    attribute(:actor_id, :uuid)
    attribute(:executor_kind, :atom, allow_nil?: false, constraints: [one_of: @group_kinds])
    attribute(:executor_id, :string)
    attribute(:executor_version, :string, allow_nil?: false)
    attribute(:executor_digest, :string, allow_nil?: false)
    attribute(:connector_key, :string)
    attribute(:connector_connection_id, :uuid)
    attribute(:canonical_connection_id, :uuid)
    attribute(:extension_id, :uuid)
    attribute(:extension_version_id, :uuid)
    attribute(:extension_digest, :string)
    attribute(:import_job_id, :uuid)
    attribute(:sync_run_id, :uuid)
    attribute(:stream, :string)
    attribute(:ingress_event_id, :string)
    attribute(:provider, :string)
    attribute(:provider_account_id, :string)
    attribute(:provider_event_id, :string)
    attribute(:provider_event_version, :string)
    attribute(:idempotency_scope, :string, allow_nil?: false)
    attribute(:idempotency_key_hash, :string, allow_nil?: false)
    attribute(:correlation_id, :string)
    attribute(:parent_group_id, :uuid)
    attribute(:root_group_id, :uuid)
    attribute(:incident_id, :uuid)
    attribute(:request_digest, :string, allow_nil?: false)
    attribute(:request_digest_codec_version, :integer, allow_nil?: false, default: 1)
    attribute(:origin_digest, :string, allow_nil?: false, writable?: false)
    attribute(:origin_digest_codec_version, :integer, allow_nil?: false, default: 1)
    attribute(:accepted_at, :utc_datetime_usec, allow_nil?: false)
    attribute(:finalized_at, :utc_datetime_usec)
    create_timestamp(:inserted_at, type: :utc_datetime_usec)
    update_timestamp(:updated_at, type: :utc_datetime_usec)
  end

  identities do
    identity(:tenant_idempotency, [:tenant_id, :idempotency_scope, :idempotency_key_hash])
    identity(:tenant_group_id, [:tenant_id, :id])
  end

  relationships do
    belongs_to(:tenant, Backfill.Resources.Tenant,
      attribute_type: :uuid,
      source_attribute: :tenant_id
    )

    belongs_to(:parent_group, __MODULE__,
      attribute_type: :uuid,
      source_attribute: :parent_group_id,
      define_attribute?: false
    )

    belongs_to(:root_group, __MODULE__,
      attribute_type: :uuid,
      source_attribute: :root_group_id,
      define_attribute?: false
    )

    has_many(:mutations, Backfill.Resources.CanonicalMutation,
      destination_attribute: :mutation_group_id
    )
  end

  actions do
    defaults([:read])
  end
end
