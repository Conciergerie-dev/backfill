# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Documents.GenericTombstoneClosureTest do
  use Backfill.DataCase, async: false

  import Backfill.TenantsFixtures

  alias Backfill.Documents.Tombstone
  alias Backfill.Provenance.GlMutationRegistry
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, LedgerMutationGroup}
  alias Backfill.Resources.Finance.JournalEntry

  test "generic GL tombstone fallback rejects every registered type without state" do
    tenant = tenant_fixture()
    Repo.put_tenant(tenant.id)
    before_counts = mutation_counts()

    for resource <- GlMutationRegistry.resources(), document_type <- resource.document_types do
      assert {:error, :authenticated_gl_tombstone_context_required} =
               Tombstone.create_and_reverse(
                 Ecto.UUID.generate(),
                 document_type,
                 tenant.id,
                 "untrusted generic tombstone"
               )
    end

    assert mutation_counts() == before_counts
  end

  test "LedgerCI scenario tombstone authority is compiled only in the test environment" do
    source =
      "../../../lib/backfill/documents/tombstone.ex"
      |> Path.expand(__DIR__)
      |> File.read!()

    assert source =~
             ~r/if Application\.compile_env\(:backfill_core, :environment\) == :test do\s+defp authorize_scenario_fallback\(/
  end

  defp mutation_counts do
    {
      Repo.aggregate(CanonicalVersion, :count, :id),
      Repo.aggregate(CanonicalMutation, :count, :id),
      Repo.aggregate(LedgerMutationGroup, :count, :id),
      Repo.aggregate(JournalEntry, :count, :id)
    }
  end
end
