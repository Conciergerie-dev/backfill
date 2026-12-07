# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.MutationContextTest do
  use ExUnit.Case, async: true

  alias Backfill.Actor
  alias Backfill.Provenance.{MutationContext, MutationEventContext}

  test "derives user identity and tenant from the authenticated actor" do
    tenant_id = Ecto.UUID.generate()
    user_id = Ecto.UUID.generate()

    actor = Actor.new(%{id: user_id}, %{id: tenant_id}, %{role: :admin})

    context =
      MutationContext.for_actor(actor, :ui,
        executor_version: "2026.07.19",
        executor_digest: "sha256:" <> String.duplicate("a", 64),
        idempotency_scope: "expense-form",
        idempotency_key: "request-1"
      )

    assert context.tenant_id == tenant_id
    assert context.initiator_kind == :user
    assert context.actor_id == user_id
    attrs = MutationContext.to_group_attributes(context)
    assert attrs.origin_digest =~ ~r/^[0-9a-f]{64}$/
    assert attrs.request_digest_codec_version == 1
    assert attrs.origin_digest_codec_version == 1
  end

  test "requires authenticated actor identity" do
    actor = Actor.for_api_client(%{id: Ecto.UUID.generate()})

    assert_raise ArgumentError, ~r/authenticated actor identity is required/, fn ->
      MutationContext.for_actor(actor, :api,
        executor_version: "v1",
        executor_digest: "digest",
        idempotency_scope: "api",
        idempotency_key: "request-1"
      )
    end
  end

  test "same-database repair context requires only an incident" do
    tenant_id = Ecto.UUID.generate()
    user_id = Ecto.UUID.generate()
    incident_id = Ecto.UUID.generate()
    actor = Actor.new(%{id: user_id}, %{id: tenant_id}, %{role: :admin})

    context =
      MutationContext.for_repair(actor,
        executor_id: "incident-correction",
        executor_version: "v1",
        executor_digest: "sha256:" <> String.duplicate("d", 64),
        idempotency_scope: "incident-correction",
        idempotency_key: "correction-1",
        incident_id: incident_id
      )

    assert context.group_kind == :repair
    assert context.incident_id == incident_id
    assert context.actor_id == user_id

    attrs = MutationContext.to_group_attributes(context)
    refute Map.has_key?(attrs, :ledger_environment_id)
    refute Map.has_key?(attrs, :ledger_evidence_id)
  end

  test "binds actor-origin contexts to the same authenticated principal" do
    tenant_id = Ecto.UUID.generate()
    actor = Actor.new(%{id: Ecto.UUID.generate()}, %{id: tenant_id}, %{role: :admin})

    context =
      MutationContext.for_actor(actor, :ui,
        executor_version: "v1",
        executor_digest: "digest",
        idempotency_scope: "expense-form",
        idempotency_key: "request-1"
      )

    other_actor = Actor.new(%{id: Ecto.UUID.generate()}, %{id: tenant_id}, %{role: :admin})

    assert MutationContext.validate_actor(context, actor) == :ok

    assert MutationContext.validate_actor(context, other_actor) ==
             {:error, :provenance_actor_mismatch}
  end

  test "binds API contexts to the authenticated API client" do
    tenant_id = Ecto.UUID.generate()
    api_client_id = Ecto.UUID.generate()

    actor = Actor.for_api_client(%{id: tenant_id}, api_client_id: api_client_id)

    context =
      MutationContext.for_actor(actor, :api,
        executor_version: "v1",
        executor_digest: "digest",
        idempotency_scope: "api",
        idempotency_key: "request-1"
      )

    other_actor =
      Actor.for_api_client(%{id: tenant_id}, api_client_id: Ecto.UUID.generate())

    assert context.initiator_kind == :api_client
    assert context.initiator_id == api_client_id
    assert MutationContext.validate_actor(context, actor) == :ok

    assert MutationContext.validate_actor(context, other_actor) ==
             {:error, :provenance_actor_mismatch}
  end

  test "centralizes the single-command group policy" do
    context =
      MutationContext.for_system(Ecto.UUID.generate(),
        executor_id: "test",
        executor_version: "v1",
        executor_digest: "digest",
        idempotency_scope: "test",
        idempotency_key: "request-1"
      )

    for kind <- [:ui, :api, :mcp, :webhook, :system, :repair] do
      assert MutationContext.single_command?(%{context | group_kind: kind})
    end

    for kind <- [:import, :connector, :extension] do
      refute MutationContext.single_command?(%{context | group_kind: kind})
    end
  end

  test "event contexts require a positive ordinal and a complete expected base" do
    context =
      MutationContext.for_system(Ecto.UUID.generate(),
        executor_id: "test",
        executor_version: "v1",
        executor_digest: "digest",
        idempotency_scope: "test",
        idempotency_key: "request-1"
      )

    assert_raise ArgumentError, ~r/group ordinal/, fn ->
      MutationEventContext.new!(context, group_ordinal: 0, event_idempotency_key: "event-1")
    end

    assert_raise ArgumentError, ~r/provided together/, fn ->
      MutationEventContext.new!(context,
        group_ordinal: 1,
        event_idempotency_key: "event-1",
        expected_base_version_id: Ecto.UUID.generate()
      )
    end

    event =
      MutationEventContext.new!(context,
        group_ordinal: 1,
        event_idempotency_key: "event-1"
      )

    assert event.group_ordinal == 1
    assert event.event_idempotency_key == "event-1"
  end
end
