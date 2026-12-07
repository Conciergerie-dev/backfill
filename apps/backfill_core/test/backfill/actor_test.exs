# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.ActorTest do
  use ExUnit.Case, async: true

  alias Backfill.Actor

  test "builds extension route actors for audit attribution" do
    tenant = %{id: Ecto.UUID.generate()}

    actor =
      Actor.for_extension_route(tenant,
        extension_key: "stripe-sync",
        auth_mode: "public",
        ip_address: "127.0.0.1"
      )

    assert actor.tenant == tenant
    assert actor.role == :member
    assert actor.scopes == ["extensions:route"]
    assert actor.api_client_id == "extension_route:stripe-sync:public"
    assert actor.api_client_name == "Extension route stripe-sync (public)"
    assert actor.ip_address == "127.0.0.1"
    assert Actor.extension_route?(actor)
  end

  test "does not mark ordinary API client actors as extension routes" do
    actor = Actor.for_api_client(%{id: Ecto.UUID.generate()}, api_client_id: Ecto.UUID.generate())

    refute Actor.extension_route?(actor)
  end
end
