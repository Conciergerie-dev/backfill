# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.DigestSend do
  @moduledoc """
  Ledger of tenant digest periods that have already been sent.
  """
  use Ash.Resource,
    domain: Backfill.Domains.Notifications,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer]

  use Backfill.ResourceRls
  use Backfill.ResourcePolicy

  postgres do
    table("digest_sends")
    repo(Backfill.Repo)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
    global?(true)
  end

  attributes do
    uuid_primary_key(:id)

    attribute :tenant_id, :uuid do
      allow_nil?(false)
    end

    attribute :digest_kind, :atom do
      constraints(one_of: [:daily, :weekly])
      allow_nil?(false)
    end

    attribute :period_start, :date do
      allow_nil?(false)
    end

    attribute :sent_at, :utc_datetime_usec do
      default(&DateTime.utc_now/0)
      allow_nil?(false)
    end

    timestamps(type: :utc_datetime_usec)
  end

  identities do
    identity(:unique_tenant_digest_period, [:tenant_id, :digest_kind, :period_start])
  end

  actions do
    defaults([:read, :destroy])

    create :create do
      primary?(true)
      accept([:tenant_id, :digest_kind, :period_start, :sent_at])
    end

    read :by_tenant_kind_period do
      argument(:tenant_id, :uuid, allow_nil?: false)
      argument(:digest_kind, :atom, allow_nil?: false)
      argument(:period_start, :date, allow_nil?: false)

      filter(
        expr(
          tenant_id == ^arg(:tenant_id) and digest_kind == ^arg(:digest_kind) and
            period_start == ^arg(:period_start)
        )
      )
    end
  end
end
