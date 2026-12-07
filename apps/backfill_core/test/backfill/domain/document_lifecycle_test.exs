# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domain.DocumentLifecycleTest do
  @moduledoc """
  Tests for document lifecycle management functions.

  These functions handle version types, document status transitions,
  tombstone creation, and version supersession.
  """
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures, only: [tenant_fixture: 0]

  alias Backfill.Domains.Document
  import Backfill.FinanceFixtures
  alias Backfill.Resources.CanonicalVersion

  describe "create_tombstone/2" do
    test "creates a tombstone version for a document" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      # Create an initial version
      {:ok, parent} = create_version(tenant.id, invoice.id, "100.00")

      # Create tombstone - reason is passed as the third positional argument
      {:ok, tombstone} =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_tombstone, %{
          document_id: invoice.id,
          document_type: "invoice",
          tenant_id: tenant.id,
          reason: "Customer deleted"
        })
        |> Ash.create(tenant: tenant.id)

      assert tombstone.version_type == :tombstone
      assert tombstone.document_status == :voided
      assert tombstone.correction_reason == "Customer deleted"
      assert tombstone.latest == true
      assert tombstone.payload["tombstone"] == true
      assert tombstone.parent_version_id == parent.id

      assert tombstone.payload_hash ==
               CanonicalVersion.tombstone_hash(tenant.id, invoice.id, parent.payload_hash)
    end

    test "tombstone payload hashes are stable for identical lineage inputs" do
      tenant_id = Ecto.UUID.generate()
      document_id = Ecto.UUID.generate()
      parent_hash = Base.encode16(:crypto.hash(:sha256, "parent-version"))

      first = CanonicalVersion.tombstone_hash(tenant_id, document_id, parent_hash)
      second = CanonicalVersion.tombstone_hash(tenant_id, document_id, parent_hash)

      assert first == second

      refute first ==
               CanonicalVersion.tombstone_hash(tenant_id, document_id, "different-parent")
    end

    test "tombstone uses default reason when not provided" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)
      {:ok, _v1} = create_version(tenant.id, invoice.id, "100.00")

      {:ok, tombstone} =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_tombstone, %{
          document_id: invoice.id,
          document_type: "invoice",
          tenant_id: tenant.id
        })
        |> Ash.create(tenant: tenant.id)

      assert tombstone.correction_reason == "Deleted from source system"
    end
  end

  describe "void_version/2" do
    test "voids a document version with a reason" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)
      {:ok, version} = create_version(tenant.id, invoice.id, "100.00")

      {:ok, voided} = Document.void_version(version, "Invoice cancelled", tenant: tenant.id)

      assert voided.document_status == :voided
      assert voided.correction_reason == "Invoice cancelled"
    end
  end

  describe "amend_version/1" do
    test "marks a document version as amended" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)
      {:ok, version} = create_version(tenant.id, invoice.id, "100.00")

      {:ok, amended} = Document.amend_version(version, tenant: tenant.id)

      assert amended.document_status == :amended
    end
  end

  describe "archive_version/1" do
    test "archives a document version" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)
      {:ok, version} = create_version(tenant.id, invoice.id, "100.00")

      {:ok, archived} = Document.archive_version(version, tenant: tenant.id)

      assert archived.document_status == :archived
    end
  end

  describe "supersede_version/2" do
    test "marks a version as superseded by another version" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      # Create v1 as current latest
      {:ok, v1} = create_version(tenant.id, invoice.id, "100.00")
      # Create v2 with latest: false initially (we'll make it the new latest later)
      {:ok, v2} = create_version_with_latest(tenant.id, invoice.id, "150.00", :update, false)

      {:ok, superseded} = Document.supersede_version(v1, v2.id, tenant: tenant.id)

      assert superseded.superseded_by == v2.id
      assert superseded.latest == false
    end
  end

  describe "version_type attribute" do
    test "defaults to :initial for new versions" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, version} = create_version(tenant.id, invoice.id, "100.00")

      assert version.version_type == :initial
    end

    test "can create update versions" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, version} = create_version_with_type(tenant.id, invoice.id, "100.00", :update)

      assert version.version_type == :update
    end

    test "can create correction versions" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, version} = create_version_with_type(tenant.id, invoice.id, "100.00", :correction)

      assert version.version_type == :correction
    end
  end

  describe "document_status attribute" do
    test "defaults to :active for new versions" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, version} = create_version(tenant.id, invoice.id, "100.00")

      assert version.document_status == :active
    end
  end

  describe "create_from_canonical defaults" do
    test "defaults version_type to :initial without parent" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      payload_map = %{
        "status" => "paid",
        "currency" => "USD",
        "total_amount" => "100.00",
        "document_date" => "2026-07-01"
      }

      payload_hash = :crypto.strong_rand_bytes(8) |> Base.encode16()

      {:ok, version} =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_from_canonical, %{
          tenant_id: tenant.id,
          document_id: invoice.id,
          document_type: "invoice",
          canonical: payload_map,
          payload_map: payload_map,
          payload_hash: payload_hash
        })
        |> Ash.create(tenant: tenant.id)

      assert version.version_type == :initial
    end

    test "defaults version_type to :update when parent exists" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)
      {:ok, parent} = create_version(tenant.id, invoice.id, "100.00")

      payload_map = %{
        "status" => "paid",
        "currency" => "USD",
        "total_amount" => "150.00",
        "document_date" => "2026-07-02"
      }

      payload_hash = :crypto.strong_rand_bytes(8) |> Base.encode16()

      {:ok, version} =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_from_canonical, %{
          tenant_id: tenant.id,
          document_id: invoice.id,
          document_type: "invoice",
          canonical: payload_map,
          payload_map: payload_map,
          payload_hash: payload_hash,
          parent_version_id: parent.id
        })
        |> Ash.create(tenant: tenant.id)

      assert version.version_type == :update
      assert version.parent_version_id == parent.id
    end

    test "infers document_status :voided from canonical status" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      payload_map = %{
        "status" => "voided",
        "currency" => "USD",
        "total_amount" => "100.00",
        "document_date" => "2026-07-03"
      }

      payload_hash = :crypto.strong_rand_bytes(8) |> Base.encode16()

      {:ok, version} =
        CanonicalVersion
        |> Ash.Changeset.for_create(:create_from_canonical, %{
          tenant_id: tenant.id,
          document_id: invoice.id,
          document_type: "invoice",
          canonical: payload_map,
          payload_map: payload_map,
          payload_hash: payload_hash
        })
        |> Ash.create(tenant: tenant.id)

      assert version.document_status == :voided
    end

    test "rejects canonical payloads without a source accounting date" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      payload_map = %{"status" => "paid", "currency" => "USD", "total_amount" => "100.00"}

      assert {:error, error} =
               CanonicalVersion
               |> Ash.Changeset.for_create(:create_from_canonical, %{
                 tenant_id: tenant.id,
                 document_id: invoice.id,
                 document_type: "invoice",
                 canonical: payload_map,
                 payload_map: payload_map,
                 payload_hash: Base.encode16(:crypto.hash(:sha256, "dateless"))
               })
               |> Ash.create(tenant: tenant.id)

      assert Exception.message(error) =~ "must include a source accounting date"
    end
  end

  # Helper functions

  defp create_invoice(tenant_id) do
    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "stripe",
          connection_id: "test",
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

  defp create_version(tenant_id, document_id, amount) do
    create_version_with_latest(tenant_id, document_id, amount, :initial, true)
  end

  defp create_version_with_type(tenant_id, document_id, amount, version_type) do
    create_version_with_latest(tenant_id, document_id, amount, version_type, true)
  end

  defp create_version_with_latest(tenant_id, document_id, amount, version_type, latest) do
    payload_hash =
      :crypto.hash(:sha256, "#{document_id}-#{System.unique_integer([:positive])}")
      |> Base.encode16()

    CanonicalVersion
    |> Ash.Changeset.for_create(:create, %{
      tenant_id: tenant_id,
      document_id: document_id,
      document_type: "invoice",
      currency: "USD",
      total_amount: Decimal.new(amount),
      document_date: Date.utc_today(),
      recorded_at: DateTime.utc_now(),
      payload_hash: payload_hash,
      payload: %{"amount" => amount},
      latest: latest,
      status: :non_posting,
      version_type: version_type,
      document_status: :active
    })
    |> Ash.create(tenant: tenant_id)
  end
end
