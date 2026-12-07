# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.Attachment do
  @moduledoc """
  Ash resource for record-level file attachments.

  Attachments are polymorphic — each row references an owning record via
  `record_type` (string) + `record_id` (UUID). Authorization is delegated
  to the owning record via `VerifyOwnerAccess` rather than using generic
  permission checks on this resource directly.

  ## Actions

  - `create` — upload a new attachment. Requires write access to the owning record.
  - `get_by_id` — fetch a single attachment. Verifies read access to the owning record
    after fetching (two-step: fetch under tenant policy, then verify owner access).
  - `list_for_record` — list all attachments for a specific record. Verifies read
    access to the owning record before filtering (one check, no N+1).
  - `destroy` — delete an attachment. Requires write access to the owning record.

  No broad "list all" read action is exposed.
  """

  require Ash.Query

  use Ash.Resource,
    domain: Backfill.Domains.Document,
    data_layer: AshPostgres.DataLayer,
    authorizers: [Ash.Policy.Authorizer],
    notifiers: [Backfill.Notifiers.AuditNotifier]

  use Backfill.ResourceRls

  postgres do
    table("attachments")
    repo(Backfill.Repo)
    identity_index_names(storage_path_unique: "attachments_storage_path_unique_idx")
    migration_types(byte_size: :integer)
  end

  multitenancy do
    strategy(:attribute)
    attribute(:tenant_id)
  end

  # Explicit policies — NOT using ResourcePolicy macro.
  # Authorization is delegated to the owning record via VerifyOwnerAccess.
  policies do
    bypass always() do
      authorize_if(actor_attribute_equals(:is_system_admin, true))
    end

    # TenantMatch is a FilterCheck — can only apply to reads/updates/destroys
    # (creates have no data to filter on). Creates are protected by RLS + VerifyOwnerAccess.
    policy action_type([:read, :update, :destroy]) do
      authorize_if({Backfill.Checks.TenantMatch, []})
    end

    policy action_type(:create) do
      authorize_if({Backfill.Checks.ActorHasTenant, []})
    end
  end

  attributes do
    uuid_primary_key(:id)
    attribute(:tenant_id, :uuid, allow_nil?: false)
    attribute(:record_type, :string, allow_nil?: false)
    attribute(:record_id, :uuid, allow_nil?: false)

    attribute(:kind, :string,
      allow_nil?: false,
      default: "attachment",
      constraints: [match: ~r/\A(receipt|attachment|generated)\z/]
    )

    attribute(:filename, :string, allow_nil?: false)
    attribute(:content_type, :string)
    attribute(:byte_size, :integer)
    attribute(:storage_path, :string, allow_nil?: false)
    attribute(:uploaded_by, :uuid)
    attribute(:meta, :map, default: %{})

    timestamps(type: :utc_datetime_usec)
  end

  actions do
    defaults([])

    # Internal read used by relationship loading (e.g., Invoice.load(:attachments)).
    # Direct calls are rejected unless Ash is loading the relationship.
    read :read_for_relationship do
      prepare(Backfill.Preparations.RequireRelationshipContext)
      prepare(Backfill.Preparations.VerifyOwnerAccessPostFetch)
    end

    create :create do
      accept([
        :tenant_id,
        :record_type,
        :record_id,
        :kind,
        :filename,
        :content_type,
        :byte_size,
        :storage_path,
        :meta
      ])

      change({Backfill.Changes.VerifyOwnerAccess, mode: :write})
      change(Backfill.Changes.SetUploadedBy)
    end

    read :get_by_id do
      get?(true)
      filter(expr(id == ^arg(:id)))

      argument :id, :uuid do
        allow_nil?(false)
      end

      prepare(Backfill.Preparations.VerifyOwnerAccessPostFetch)
    end

    read :list_for_record do
      argument :record_type, :string do
        allow_nil?(false)
      end

      argument :record_id, :uuid do
        allow_nil?(false)
      end

      prepare(Backfill.Preparations.VerifyOwnerAccess)

      filter(expr(record_type == ^arg(:record_type) and record_id == ^arg(:record_id)))
    end

    destroy :destroy do
      require_atomic?(false)
      change({Backfill.Changes.VerifyOwnerAccess, mode: :write})
      change(Backfill.Changes.EnqueueAttachmentCleanup)
    end
  end

  identities do
    identity(:storage_path_unique, [:tenant_id, :record_type, :record_id, :storage_path])
  end
end
