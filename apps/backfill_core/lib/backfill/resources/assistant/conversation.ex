# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Assistant.Conversation do
  @moduledoc "Private, tenant-scoped assistant conversation."
  use Ash.Resource,
    domain: Backfill.Domains.Assistant,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, write: "finance:read"

  postgres do
    table("assistant_conversations")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:user_id, :uuid, allow_nil?: false, writable?: false)
    attribute(:title, :string, allow_nil?: false, constraints: [max_length: 160])
    timestamps(type: :utc_datetime_usec)
  end

  policies do
    policy action_type([:read, :update, :destroy]) do
      authorize_if({Backfill.Assistant.Owner, []})
    end
  end

  actions do
    defaults([:read])

    create :create do
      accept([:tenant_id, :title])

      change(fn changeset, context ->
        Ash.Changeset.force_change_attribute(
          changeset,
          :user_id,
          Backfill.Actor.user_id(context.actor)
        )
      end)
    end
  end
end
