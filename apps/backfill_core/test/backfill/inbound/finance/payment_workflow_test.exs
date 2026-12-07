# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.PaymentWorkflowTest do
  use Backfill.DataCase, async: true

  import Backfill.TenantsFixtures

  alias Backfill.Inbound.Finance.PaymentWorkflow
  alias Backfill.Resources.Finance.Payment

  require Ash.Query

  setup do
    tenant = tenant_fixture()

    connection =
      Ash.create!(
        Backfill.Resources.TenantConnection,
        %{
          connector: "test",
          connection_id: "test_#{System.unique_integer([:positive])}",
          label: "Test Connection",
          enabled: true,
          config: %{}
        },
        tenant: tenant.id
      )

    %{tenant: tenant, connection: connection}
  end

  test "confirm/2 transitions a pending payment to completed", %{
    tenant: tenant,
    connection: connection
  } do
    assert {:ok, created} = PaymentWorkflow.process(tenant, pending_payload(connection.id))

    payment = get_payment!(tenant.id, created.document_id)
    assert payment.status == :pending

    assert {:ok, _confirmed} = PaymentWorkflow.confirm(payment, tenant: tenant.id)

    # The previous implementation routed confirm through the `:update` action,
    # which does not accept `:status` — so the status change was silently dropped
    # and the payment stayed `:pending`. It must now actually complete.
    assert get_payment!(tenant.id, created.document_id).status == :completed
  end

  defp get_payment!(tenant_id, id) do
    Payment
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one!(tenant: tenant_id, authorize?: false)
  end

  defp pending_payload(connection_id) do
    %{
      "payment_id" => "pmt_#{System.unique_integer([:positive])}",
      "connection_id" => connection_id,
      "amount" => "100.00",
      "currency" => "USD",
      "status" => "pending",
      "payment_method" => "credit_card",
      "occurred_at" => ~U[2025-01-01 12:00:00Z]
    }
  end
end
