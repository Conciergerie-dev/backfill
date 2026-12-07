# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Domain.PointInTimeTest do
  @moduledoc """
  Tests for point-in-time query functions in the Domain.

  These functions allow querying document versions as they existed at specific points in time.
  """
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures, only: [tenant_fixture: 0]

  alias Backfill.Domains.Document
  import Backfill.FinanceFixtures
  alias Backfill.Resources.CanonicalVersion

  describe "list_document_versions/1" do
    test "returns all versions for a document in descending order by recorded_at" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      # Create three versions at different times (only the last one should have latest=true)
      {:ok, v1} = create_version(tenant.id, invoice.id, ~U[2024-01-01 10:00:00Z], "100.00", false)
      {:ok, v2} = create_version(tenant.id, invoice.id, ~U[2024-01-02 10:00:00Z], "150.00", false)
      {:ok, v3} = create_version(tenant.id, invoice.id, ~U[2024-01-03 10:00:00Z], "200.00", true)

      {:ok, versions} = Document.list_document_versions(invoice.id, tenant: tenant.id)

      assert length(versions) == 3
      # Most recent first
      assert Enum.at(versions, 0).id == v3.id
      assert Enum.at(versions, 1).id == v2.id
      assert Enum.at(versions, 2).id == v1.id
    end

    test "returns empty list for non-existent document" do
      tenant = tenant_fixture()
      document_id = Ecto.UUID.generate()

      {:ok, versions} = Document.list_document_versions(document_id, tenant: tenant.id)

      assert versions == []
    end
  end

  describe "get_latest_document_version/1" do
    test "returns the version with latest=true" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      # Create versions - only the last one should have latest=true
      {:ok, _v1} =
        create_version(tenant.id, invoice.id, ~U[2024-01-01 10:00:00Z], "100.00", false)

      {:ok, v2} = create_version(tenant.id, invoice.id, ~U[2024-01-02 10:00:00Z], "150.00", true)

      {:ok, latest} = Document.get_latest_document_version(invoice.id, tenant: tenant.id)

      assert latest.id == v2.id
      assert latest.latest == true
    end

    test "returns error for non-existent document" do
      tenant = tenant_fixture()
      document_id = Ecto.UUID.generate()

      result = Document.get_latest_document_version(document_id, tenant: tenant.id)

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} = result
    end
  end

  describe "get_document_version_at/2" do
    test "returns the version that was current at the specified time" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, v1} = create_version(tenant.id, invoice.id, ~U[2024-01-01 10:00:00Z], "100.00", false)
      {:ok, v2} = create_version(tenant.id, invoice.id, ~U[2024-01-02 10:00:00Z], "150.00", false)
      {:ok, _v3} = create_version(tenant.id, invoice.id, ~U[2024-01-03 10:00:00Z], "200.00", true)

      # Query at different points in time
      {:ok, at_jan_1} =
        Document.get_document_version_at(
          invoice.id,
          ~U[2024-01-01 12:00:00Z],
          tenant: tenant.id
        )

      {:ok, at_jan_2} =
        Document.get_document_version_at(
          invoice.id,
          ~U[2024-01-02 12:00:00Z],
          tenant: tenant.id
        )

      assert at_jan_1.id == v1.id
      assert Decimal.equal?(at_jan_1.total_amount, Decimal.new("100.00"))

      assert at_jan_2.id == v2.id
      assert Decimal.equal?(at_jan_2.total_amount, Decimal.new("150.00"))
    end

    test "returns error when querying before any version exists" do
      tenant = tenant_fixture()
      invoice = create_invoice(tenant.id)

      {:ok, _v1} = create_version(tenant.id, invoice.id, ~U[2024-01-02 10:00:00Z], "100.00", true)

      result =
        Document.get_document_version_at(
          invoice.id,
          ~U[2024-01-01 10:00:00Z],
          tenant: tenant.id
        )

      assert {:error, %Ash.Error.Invalid{errors: [%Ash.Error.Query.NotFound{}]}} = result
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

  defp create_version(tenant_id, document_id, recorded_at, amount, latest) do
    payload_hash = :crypto.hash(:sha256, "#{document_id}-#{recorded_at}") |> Base.encode16()

    CanonicalVersion
    |> Ash.Changeset.for_create(:create, %{
      tenant_id: tenant_id,
      document_id: document_id,
      document_type: "invoice",
      currency: "USD",
      total_amount: Decimal.new(amount),
      document_date: Date.utc_today(),
      recorded_at: recorded_at,
      payload_hash: payload_hash,
      payload: %{"amount" => amount},
      latest: latest,
      status: :non_posting
    })
    |> Ash.create(tenant: tenant_id)
  end
end
