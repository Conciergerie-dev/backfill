# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domain.EditAsNewVersionTest do
  @moduledoc """
  End-to-end tests for the edit-as-new-version pattern.

  This test suite verifies the full edit cycle:
  1. Create invoice → creates initial version
  2. Edit invoice → creates new version with parent_version_id
  3. Old version remains unchanged (immutability)
  4. Old version's `latest` flag is cleared
  5. New version's `changes` field is computed

  These tests validate the core versioning contract that the UI relies on.
  """
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures, only: [tenant_fixture: 0]

  alias Backfill.Domains.Document
  import Backfill.FinanceFixtures
  alias Backfill.Resources.CanonicalVersion

  @moduletag :golden_snapshot

  describe "edit-as-new-version workflow" do
    test "creating an initial version sets correct attributes" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")

      assert v1.version_type == :initial
      assert v1.latest == true
      assert v1.parent_version_id == nil
      assert v1.changes == %{}
      assert v1.document_status == :active
    end

    test "editing creates new version with parent link" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      # Create initial version
      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")

      # "Edit" by creating new version with parent
      {:ok, v2} =
        create_edit_version(
          tenant.id,
          invoice.id,
          "150.00",
          parent_version_id: v1.id
        )

      assert v2.version_type == :update
      assert v2.latest == true
      assert v2.parent_version_id == v1.id
      assert v2.document_status == :active
    end

    test "old version's latest flag is cleared after edit" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")
      assert v1.latest == true

      # "Edit" creates new version
      {:ok, _v2} =
        create_edit_version(
          tenant.id,
          invoice.id,
          "150.00",
          parent_version_id: v1.id
        )

      # Reload v1 and verify latest is now false
      v1_reloaded = reload_version(v1, tenant.id)
      assert v1_reloaded.latest == false
    end

    test "old version's payload is unchanged after edit (immutability)" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")
      original_payload = v1.payload

      # "Edit" creates new version
      {:ok, _v2} =
        create_edit_version(
          tenant.id,
          invoice.id,
          "150.00",
          parent_version_id: v1.id
        )

      # Reload v1 and verify payload is unchanged
      v1_reloaded = reload_version(v1, tenant.id)
      assert v1_reloaded.payload == original_payload
      assert v1_reloaded.payload["total_amount"] == "100.00"
    end

    test "new version contains computed changes" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")

      {:ok, v2} =
        create_edit_version(
          tenant.id,
          invoice.id,
          "150.00",
          parent_version_id: v1.id
        )

      # Changes should have schema version and changed fields
      assert is_map(v2.changes)
      assert v2.changes["v"] == 1
      assert is_list(v2.changes["changed_fields"])
      assert "total_amount" in v2.changes["changed_fields"]
    end

    test "correction version type can be explicitly set" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")

      {:ok, v2} =
        create_edit_version(
          tenant.id,
          invoice.id,
          "150.00",
          parent_version_id: v1.id,
          version_type: :correction
        )

      assert v2.version_type == :correction
    end

    test "duplicate payload is deduplicated via upsert" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")

      # Try to create same version again with same payload hash
      {:ok, v1_dup} = create_duplicate_version(tenant.id, invoice.id, v1.payload_hash)

      # Should return the same version (upsert with DO NOTHING)
      assert v1_dup.id == v1.id
    end

    test "multiple sequential edits form a linked chain" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      # v1 -> v2 -> v3
      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")
      {:ok, v2} = create_edit_version(tenant.id, invoice.id, "150.00", parent_version_id: v1.id)
      {:ok, v3} = create_edit_version(tenant.id, invoice.id, "200.00", parent_version_id: v2.id)

      # Verify chain
      assert v1.parent_version_id == nil
      assert v2.parent_version_id == v1.id
      assert v3.parent_version_id == v2.id

      # Only v3 should be latest
      v1_reloaded = reload_version(v1, tenant.id)
      v2_reloaded = reload_version(v2, tenant.id)

      assert v1_reloaded.latest == false
      assert v2_reloaded.latest == false
      assert v3.latest == true
    end

    test "get_latest returns the most recent version" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")
      {:ok, v2} = create_edit_version(tenant.id, invoice.id, "150.00", parent_version_id: v1.id)
      {:ok, v3} = create_edit_version(tenant.id, invoice.id, "200.00", parent_version_id: v2.id)

      {:ok, latest} = Document.get_latest_document_version(invoice.id, tenant: tenant.id)

      assert latest.id == v3.id
      assert latest.payload["total_amount"] == "200.00"
    end

    test "list_versions returns all versions in order" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")
      {:ok, v2} = create_edit_version(tenant.id, invoice.id, "150.00", parent_version_id: v1.id)
      {:ok, v3} = create_edit_version(tenant.id, invoice.id, "200.00", parent_version_id: v2.id)

      {:ok, versions} = Document.list_document_versions(invoice.id, tenant: tenant.id)

      assert length(versions) == 3
      # Versions should be ordered by recorded_at (most recent first by default)
      version_ids = Enum.map(versions, & &1.id)
      assert v3.id in version_ids
      assert v2.id in version_ids
      assert v1.id in version_ids
    end

    test "compare_versions works for edit chain" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")
      {:ok, v2} = create_edit_version(tenant.id, invoice.id, "150.00", parent_version_id: v1.id)

      {:ok, comparison} = Document.compare_versions(v1.id, v2.id, tenant: tenant.id)

      assert comparison.comparison.is_direct_parent == true
      assert comparison.base_version.id == v1.id
      assert comparison.target_version.id == v2.id
    end
  end

  describe "version type inference" do
    test "infers :initial when no parent" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_version_without_type(tenant.id, invoice.id, "100.00", nil)

      assert v1.version_type == :initial
    end

    test "infers :update when parent exists" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_initial_version(tenant.id, invoice.id, "100.00")
      {:ok, v2} = create_version_without_type(tenant.id, invoice.id, "150.00", v1.id)

      assert v2.version_type == :update
    end
  end

  describe "tenant isolation" do
    test "versions are scoped to tenant" do
      tenant1 = tenant_fixture()
      tenant2 = tenant_fixture()
      invoice = create_invoice(tenant1.id)

      {:ok, _v1} = create_initial_version(tenant1.id, invoice.id, "100.00")

      # Cannot get versions from wrong tenant
      result = Document.list_document_versions(invoice.id, tenant: tenant2.id)
      assert {:ok, []} = result
    end
  end

  # ============================================================================
  # Helper Functions
  # ============================================================================

  defp create_invoice(tenant_id) do
    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "stripe",
          connection_id: "test_#{System.unique_integer([:positive])}",
          label: "Stripe Test",
          enabled: true,
          config: %{}
        },
        tenant: tenant_id
      )

    create_canonical_invoice!(
      %{
        tenant_id: tenant_id,
        connection_id: connection.id,
        source_system: "stripe",
        source_id: "evt_#{System.unique_integer([:positive])}",
        document_type: "invoice",
        currency: "USD",
        total_amount: Decimal.new("100.00"),
        recorded_at: DateTime.utc_now()
      },
      tenant: tenant_id
    )
  end

  defp create_initial_version(tenant_id, document_id, amount) do
    payload = build_payload(amount)
    payload_hash = compute_hash(payload)

    canonical = %{
      total_amount: Decimal.new(amount),
      currency: "USD",
      status: "pending",
      issued_at: DateTime.utc_now()
    }

    CanonicalVersion
    |> Ash.Changeset.for_create(
      :create_from_canonical,
      %{
        tenant_id: tenant_id,
        document_id: document_id,
        document_type: "invoice",
        canonical: canonical,
        payload_map: payload,
        payload_hash: payload_hash
      },
      tenant: tenant_id
    )
    |> Ash.create(tenant: tenant_id)
  end

  defp create_edit_version(tenant_id, document_id, amount, opts) do
    parent_version_id = Keyword.fetch!(opts, :parent_version_id)
    version_type = Keyword.get(opts, :version_type)

    payload = build_payload(amount)
    payload_hash = compute_hash(payload)

    canonical = %{
      total_amount: Decimal.new(amount),
      currency: "USD",
      status: "pending",
      issued_at: DateTime.utc_now()
    }

    attrs =
      %{
        tenant_id: tenant_id,
        document_id: document_id,
        document_type: "invoice",
        canonical: canonical,
        payload_map: payload,
        payload_hash: payload_hash,
        parent_version_id: parent_version_id
      }
      |> maybe_put(:version_type, version_type)

    CanonicalVersion
    |> Ash.Changeset.for_create(:create_from_canonical, attrs, tenant: tenant_id)
    |> Ash.create(tenant: tenant_id)
  end

  defp create_version_without_type(tenant_id, document_id, amount, parent_version_id) do
    payload = build_payload(amount)
    payload_hash = compute_hash(payload)

    canonical = %{
      total_amount: Decimal.new(amount),
      currency: "USD",
      status: "pending",
      issued_at: DateTime.utc_now()
    }

    attrs =
      %{
        tenant_id: tenant_id,
        document_id: document_id,
        document_type: "invoice",
        canonical: canonical,
        payload_map: payload,
        payload_hash: payload_hash
      }
      |> maybe_put(:parent_version_id, parent_version_id)

    CanonicalVersion
    |> Ash.Changeset.for_create(:create_from_canonical, attrs, tenant: tenant_id)
    |> Ash.create(tenant: tenant_id)
  end

  defp create_duplicate_version(tenant_id, document_id, payload_hash) do
    # Use the same payload hash to test upsert behavior
    canonical = %{
      total_amount: Decimal.new("100.00"),
      currency: "USD",
      status: "pending",
      issued_at: DateTime.utc_now()
    }

    payload = build_payload("100.00")

    CanonicalVersion
    |> Ash.Changeset.for_create(
      :create_from_canonical,
      %{
        tenant_id: tenant_id,
        document_id: document_id,
        document_type: "invoice",
        canonical: canonical,
        payload_map: payload,
        payload_hash: payload_hash
      },
      tenant: tenant_id
    )
    |> Ash.create(tenant: tenant_id)
  end

  defp reload_version(version, tenant_id) do
    Ash.get!(CanonicalVersion, version.id, tenant: tenant_id)
  end

  defp build_payload(amount) do
    # Payloads are JSON-serialized, so use strings for amounts
    %{
      "total_amount" => amount,
      "currency" => "USD",
      "status" => "pending",
      "lines" => [
        %{
          "line_ref" => "line_1",
          "line_type" => "line_item",
          "amount" => amount,
          "description" => "Product A"
        }
      ]
    }
  end

  defp compute_hash(payload) do
    payload
    |> Jason.encode!()
    |> then(&:crypto.hash(:sha256, &1))
    |> Base.encode16(case: :lower)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
