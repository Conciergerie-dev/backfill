# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Resources.AuditCoverageTest do
  @moduledoc """
  Ensures every GL-posting resource records an audit trail.

  These resources produce journal entries, so a mutation that is not audited is
  a posted financial change with no record of who made it. `BankTransfer`,
  `Deposit`, and `RefundReceipt` each shipped without `AuditNotifier` and were
  only caught by a manual review; this test is the mechanical guard so the next
  resource cannot repeat it.

  The inventory is derived from `Backfill.Provenance.GlMutationRegistry`, which
  is the code-owned authority for the GL-posting set, so adding a resource there
  automatically extends this check.
  """
  use ExUnit.Case, async: true

  alias Ash.Resource.Info, as: ResourceInfo
  alias Backfill.Notifiers.AuditNotifier
  alias Backfill.Provenance.GlMutationRegistry

  test "every GL-posting resource declares AuditNotifier" do
    resources = Enum.map(GlMutationRegistry.resources(), & &1.resource)

    assert resources != [], "No GL resources found — check GlMutationRegistry"

    missing =
      Enum.reject(resources, fn resource ->
        AuditNotifier in ResourceInfo.notifiers(resource)
      end)

    assert missing == [],
           """
           GL-posting resources missing `Backfill.Notifiers.AuditNotifier`:

           #{Enum.map_join(missing, "\n", &"  - #{inspect(&1)}")}

           These resources create journal entries. Without the notifier their
           mutations post to the GL with no audit record of the actor. Add it to
           the resource's `notifiers:` list:

               notifiers: [Backfill.Notifiers.AuditNotifier]
           """
  end
end
