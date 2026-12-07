# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Assistant.Message do
  @moduledoc "Persisted user turn or streamed assistant response."
  use Ash.Resource,
    domain: Backfill.Domains.Assistant,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy, write: "finance:read"

  postgres do
    table("assistant_messages")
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
    attribute(:conversation_id, :uuid, allow_nil?: false)
    attribute(:role, :atom, constraints: [one_of: [:user, :assistant]], allow_nil?: false)
    attribute(:text, :string, default: "", constraints: [max_length: 100_000])

    attribute(:status, :atom,
      default: :complete,
      constraints: [one_of: [:complete, :running, :interrupted, :failed]]
    )

    attribute(:data, :map, default: %{})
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
      accept([:tenant_id, :conversation_id, :role, :text, :status, :data])

      change(fn changeset, context ->
        Ash.Changeset.force_change_attribute(
          changeset,
          :user_id,
          Backfill.Actor.user_id(context.actor)
        )
      end)
    end

    update :update do
      accept([:text, :status, :data])
    end
  end
end
