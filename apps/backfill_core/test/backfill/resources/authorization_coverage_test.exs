# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.AuthorizationCoverageTest do
  @moduledoc """
  Ensures every Ash resource in the application has Ash.Policy.Authorizer
  configured. This prevents new resources from being added without
  authorization policies.
  """
  use ExUnit.Case, async: true

  @domains [
    Backfill.Domains.Banking,
    Backfill.Domains.Document,
    Backfill.Domains.Finance,
    Backfill.Domains.Import,
    Backfill.Domains.Inbox,
    Backfill.Domains.Ledger,
    Backfill.Domains.LedgerCI,
    Backfill.Domains.Notifications,
    Backfill.Domains.Platform,
    Backfill.Domains.Procurement,
    Backfill.Domains.Stripe,
    Backfill.Domains.Workflow
  ]

  test "all domains have authorize :when_requested" do
    for domain <- @domains do
      assert Ash.Domain.Info.authorize(domain) == :when_requested,
             "#{inspect(domain)} is missing `authorization do authorize(:when_requested) end`"
    end
  end

  test "all resources have Ash.Policy.Authorizer" do
    resources =
      @domains
      |> Enum.flat_map(&Ash.Domain.Info.resources/1)
      |> Enum.uniq()

    assert resources != [], "No resources found — check domain list"

    for resource <- resources do
      authorizers = Ash.Resource.Info.authorizers(resource)

      assert Ash.Policy.Authorizer in authorizers,
             "#{inspect(resource)} is missing `authorizers: [Ash.Policy.Authorizer]`"
    end
  end
end
