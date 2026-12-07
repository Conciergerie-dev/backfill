# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.SetupTest do
  use Backfill.DataCase

  import Backfill.TenantsFixtures

  alias Ash
  import Backfill.FinanceFixtures
  alias Backfill.Setup
  alias Backfill.Policies
  alias Backfill.PoliciesFixtures
  alias Backfill.Resources.TenantConnection
  alias Decimal

  setup do
    Setup.reset_all_steps()
    Setup.seed_initial_steps()
    tenant = tenant_fixture()
    %{tenant: tenant}
  end

  test "auto_complete_steps leaves steps pending without data" do
    Setup.auto_complete_steps()

    assert Setup.get_step("configure_inbound").status == "pending"
    assert Setup.get_step("configure_policies").status == "pending"
  end

  test "auto_complete_steps marks steps once data exists", %{tenant: tenant} do
    insert_document(tenant.id)
    insert_connector(tenant.id, "inbound")
    insert_connector(tenant.id, "outbound")

    Policies.create_policy(
      %{
        tenant_id: tenant.id,
        name: "Revenue Policy",
        policy_type: "custom",
        category: "custom",
        status: "draft"
      },
      actor: PoliciesFixtures.policy_actor(tenant.id)
    )

    Setup.auto_complete_steps()

    assert Setup.get_step("configure_inbound").status == "completed"
    assert Setup.get_step("configure_outbound").status == "completed"
    assert Setup.get_step("configure_policies").status == "completed"
    assert Setup.get_step("test_inbound").status == "completed"
  end

  test "an invoice in another company does not verify the inbound connection", %{tenant: tenant} do
    other = tenant_fixture()
    insert_document(other.id)
    insert_connector(tenant.id, "inbound")

    Setup.auto_complete_steps()

    assert Setup.get_step("configure_inbound").status == "completed"
    assert Setup.get_step("test_inbound").status == "pending"
  end

  defp insert_document(tenant_id) do
    connection =
      Ash.create!(
        TenantConnection,
        %{
          connector: "seed",
          connection_id: "seed",
          label: "Seed Connection",
          enabled: true,
          config: %{}
        },
        tenant: tenant_id
      )

    create_canonical_invoice!(
      %{
        tenant_id: tenant_id,
        connection_id: connection.id,
        source_system: "seed",
        source_id: Ecto.UUID.generate(),
        document_type: "invoice",
        document_number: "INV-#{System.unique_integer()}",
        approval_status: :approved,
        payment_status: :unpaid,
        currency: "USD",
        total_amount: Decimal.new("100.00"),
        recorded_at: DateTime.utc_now(),
        document_date: Date.utc_today(),
        effective_date: Date.utc_today()
      },
      tenant: tenant_id
    )
  end

  defp insert_connector(tenant_id, config_type) do
    # Create a TenantConnection using Ash (tenant_id is handled by multitenancy)
    Ash.create!(
      TenantConnection,
      %{
        connector: "#{config_type}_connector",
        connection_id: "test",
        label: "#{String.capitalize(config_type)} Connector",
        enabled: true,
        config: %{}
      },
      tenant: tenant_id
    )
  end
end
