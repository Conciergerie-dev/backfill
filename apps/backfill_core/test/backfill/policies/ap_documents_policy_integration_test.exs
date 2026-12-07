# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.APDocumentsPolicyIntegrationTest do
  @moduledoc """
  Integration tests for AP documents → CanonicalVersion → policy execution flow.

  Tests VendorBill, BillPayment, and VendorCredit reactors create versions and enqueue policies.
  """
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Ash
  alias Backfill.Inbound.Finance.BillPaymentReactor
  alias Backfill.Inbound.Finance.VendorBillReactor
  alias Backfill.Inbound.Finance.VendorCreditReactor
  alias Backfill.Resources.CanonicalVersion
  alias Backfill.Resources.TenantConnection
  alias Backfill.Workers.RunPoliciesWorker
  import Backfill.TenantsFixtures
  require Ash.Query

  @accounting_date "2026-01-15"

  describe "vendor bill versioning" do
    setup do
      tenant = tenant_fixture(with_default_chart: true)

      connection =
        Ash.create!(
          TenantConnection,
          %{
            connector: "test",
            connection_id: "test_#{System.unique_integer([:positive])}",
            label: "Test Connection",
            enabled: true,
            config: %{}
          },
          tenant: tenant.id
        )

      {:ok, tenant: tenant, connection: connection}
    end

    test "vendor bill reactor creates version and enqueues policy", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "bill_id" => "vb_#{System.unique_integer([:positive])}",
        "connection_id" => connection.id,
        "document_number" => "VB-001",
        "vendor_id" => "vendor_123",
        "total_amount" => "500.00",
        "currency" => "USD",
        "status" => "open",
        "bill_date" => @accounting_date,
        "due_date" => "2026-02-14",
        "source_system" => "test"
      }

      {:ok, result} =
        Reactor.run(VendorBillReactor, %{tenant: tenant, payload: payload})

      assert result.document_type == "vendor_bill"
      assert result.document_id
      assert result.document_version_id

      version_id = result.document_version_id

      version =
        CanonicalVersion
        |> Ash.Query.filter(id == ^version_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert version.document_type == "vendor_bill"

      assert_enqueued(
        worker: RunPoliciesWorker,
        args: %{version_id: result.document_version_id, tenant_id: tenant.id}
      )
    end

    test "vendor bill update creates new version with parent chain", %{
      tenant: tenant,
      connection: connection
    } do
      base_id = "vb_update_#{System.unique_integer([:positive])}"

      payload_v1 = %{
        "bill_id" => base_id,
        "connection_id" => connection.id,
        "document_number" => "VB-002",
        "vendor_id" => "vendor_456",
        "total_amount" => "100.00",
        "currency" => "USD",
        "status" => "open",
        "bill_date" => @accounting_date,
        "source_system" => "test"
      }

      {:ok, result_v1} =
        Reactor.run(VendorBillReactor, %{tenant: tenant, payload: payload_v1})

      payload_v2 = %{
        "bill_id" => base_id,
        "connection_id" => connection.id,
        "document_number" => "VB-002",
        "vendor_id" => "vendor_456",
        "total_amount" => "150.00",
        "currency" => "USD",
        "status" => "paid",
        "bill_date" => @accounting_date,
        "source_system" => "test"
      }

      {:ok, result_v2} =
        Reactor.run(VendorBillReactor, %{tenant: tenant, payload: payload_v2})

      assert result_v1.document_id == result_v2.document_id
      assert result_v1.document_version_id != result_v2.document_version_id

      v2_id = result_v2.document_version_id

      v2 =
        CanonicalVersion
        |> Ash.Query.filter(id == ^v2_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert v2.parent_version_id == result_v1.document_version_id
    end
  end

  describe "bill payment versioning" do
    setup do
      tenant = tenant_fixture(with_default_chart: true)

      connection =
        Ash.create!(
          TenantConnection,
          %{
            connector: "test",
            connection_id: "test_#{System.unique_integer([:positive])}",
            label: "Test Connection",
            enabled: true,
            config: %{}
          },
          tenant: tenant.id
        )

      {:ok, tenant: tenant, connection: connection}
    end

    test "bill payment reactor creates version and enqueues policy", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "payment_id" => "bp_#{System.unique_integer([:positive])}",
        "connection_id" => connection.id,
        "vendor_id" => "vendor_123",
        "bill_id" => "vb_456",
        "amount" => "500.00",
        "currency" => "USD",
        "status" => "completed",
        "payment_date" => @accounting_date,
        "payment_method" => "check",
        "source_system" => "test"
      }

      {:ok, result} =
        Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: payload})

      assert result.document_type == "bill_payment"
      assert result.document_id
      assert result.document_version_id

      version_id = result.document_version_id

      version =
        CanonicalVersion
        |> Ash.Query.filter(id == ^version_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert version.document_type == "bill_payment"

      assert_enqueued(
        worker: RunPoliciesWorker,
        args: %{version_id: result.document_version_id, tenant_id: tenant.id}
      )
    end

    test "bill payment update creates new version with parent chain", %{
      tenant: tenant,
      connection: connection
    } do
      base_id = "bp_update_#{System.unique_integer([:positive])}"

      payload_v1 = %{
        "payment_id" => base_id,
        "connection_id" => connection.id,
        "vendor_id" => "vendor_789",
        "amount" => "200.00",
        "currency" => "USD",
        "status" => "pending",
        "payment_date" => @accounting_date,
        "source_system" => "test"
      }

      {:ok, result_v1} =
        Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: payload_v1})

      payload_v2 = %{
        "payment_id" => base_id,
        "connection_id" => connection.id,
        "vendor_id" => "vendor_789",
        "amount" => "200.00",
        "currency" => "USD",
        "status" => "completed",
        "payment_date" => @accounting_date,
        "source_system" => "test"
      }

      {:ok, result_v2} =
        Reactor.run(BillPaymentReactor, %{tenant: tenant, payload: payload_v2})

      assert result_v1.document_id == result_v2.document_id
      assert result_v1.document_version_id != result_v2.document_version_id

      v2_id = result_v2.document_version_id

      v2 =
        CanonicalVersion
        |> Ash.Query.filter(id == ^v2_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert v2.parent_version_id == result_v1.document_version_id
    end
  end

  describe "vendor credit versioning" do
    setup do
      tenant = tenant_fixture(with_default_chart: true)

      connection =
        Ash.create!(
          TenantConnection,
          %{
            connector: "test",
            connection_id: "test_#{System.unique_integer([:positive])}",
            label: "Test Connection",
            enabled: true,
            config: %{}
          },
          tenant: tenant.id
        )

      {:ok, tenant: tenant, connection: connection}
    end

    test "vendor credit reactor creates version and enqueues policy", %{
      tenant: tenant,
      connection: connection
    } do
      payload = %{
        "credit_id" => "vc_#{System.unique_integer([:positive])}",
        "connection_id" => connection.id,
        "document_number" => "VC-001",
        "vendor_id" => "vendor_123",
        "total_amount" => "100.00",
        "currency" => "USD",
        "status" => "open",
        "credit_date" => @accounting_date,
        "source_system" => "test"
      }

      {:ok, result} =
        Reactor.run(VendorCreditReactor, %{tenant: tenant, payload: payload})

      assert result.document_type == "finance.vendor_credit"
      assert result.document_id
      assert result.document_version_id

      version_id = result.document_version_id

      version =
        CanonicalVersion
        |> Ash.Query.filter(id == ^version_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert version.document_type == "finance.vendor_credit"

      assert_enqueued(
        worker: RunPoliciesWorker,
        args: %{version_id: result.document_version_id, tenant_id: tenant.id}
      )
    end

    test "vendor credit update creates new version with parent chain", %{
      tenant: tenant,
      connection: connection
    } do
      base_id = "vc_update_#{System.unique_integer([:positive])}"

      payload_v1 = %{
        "credit_id" => base_id,
        "connection_id" => connection.id,
        "document_number" => "VC-002",
        "vendor_id" => "vendor_456",
        "total_amount" => "75.00",
        "currency" => "USD",
        "status" => "open",
        "credit_date" => @accounting_date,
        "source_system" => "test"
      }

      {:ok, result_v1} =
        Reactor.run(VendorCreditReactor, %{tenant: tenant, payload: payload_v1})

      payload_v2 = %{
        "credit_id" => base_id,
        "connection_id" => connection.id,
        "document_number" => "VC-002",
        "vendor_id" => "vendor_456",
        "total_amount" => "75.00",
        "currency" => "USD",
        "status" => "applied",
        "credit_date" => @accounting_date,
        "source_system" => "test"
      }

      {:ok, result_v2} =
        Reactor.run(VendorCreditReactor, %{tenant: tenant, payload: payload_v2})

      assert result_v1.document_id == result_v2.document_id
      assert result_v1.document_version_id != result_v2.document_version_id

      v2_id = result_v2.document_version_id

      v2 =
        CanonicalVersion
        |> Ash.Query.filter(id == ^v2_id)
        |> Ash.Query.set_tenant(tenant.id)
        |> Ash.read_one!()

      assert v2.parent_version_id == result_v1.document_version_id
    end
  end
end
