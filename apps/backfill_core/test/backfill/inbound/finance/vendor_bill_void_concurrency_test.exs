# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.VendorBillVoidConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Backfill.Actor
  alias Backfill.Domains.Ledger
  alias Backfill.Inbound.Finance.{BillPaymentWorkflow, VendorBillWorkflow}
  alias Backfill.Repo
  alias Backfill.Resources.{CanonicalMutation, CanonicalVersion, DocumentEdge}
  alias Backfill.Resources.Finance.{Account, BillPayment, VendorBill}
  alias Backfill.TenantContext
  alias Backfill.TenantsFixtures
  alias Ecto.Adapters.SQL.Sandbox

  setup do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    on_exit(fn -> Sandbox.checkin(Repo) end)
  end

  @tag :production_shaped
  test "a settlement holding the bill row makes void fail promptly and rolls back cleanly" do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    TenantContext.put(tenant.id)

    try do
      context = bill_context(tenant)
      before_void = counts(tenant.id)
      owner = self()

      payment = Task.async(fn -> settle_after_release(context, owner) end)

      try do
        assert_receive {:bill_locked, payment_pid}, 5_000
        assert payment_pid == payment.pid

        assert {:error, reason} =
                 VendorBillWorkflow.process(
                   tenant,
                   context.bill,
                   options(context.actor, :void, "void-with-settlement", context.bill.id)
                 )

        assert inspect(reason) =~ "vendor_bill_busy"
        assert counts(tenant.id) == before_void
        # The NOWAIT error aborts its transaction. The public workflow must have
        # rolled it back, leaving this same checked-out connection usable.
        assert Repo.query!("SELECT 1").rows == [[1]]

        send(payment.pid, :settle)
        assert {:ok, payment_result} = Task.await(payment, 15_000)

        Repo.with_tenant(tenant.id, fn ->
          assert Repo.get!(BillPayment, payment_result.document_id).status == :completed
          assert Repo.get!(VendorBill, context.bill.id).payment_status == :paid

          assert Repo.aggregate(
                   from(edge in DocumentEdge, where: edge.tenant_id == ^tenant.id),
                   :count
                 ) == 1
        end)

        after_payment = counts(tenant.id)

        assert {:error, reason} =
                 VendorBillWorkflow.process(
                   tenant,
                   context.bill,
                   options(context.actor, :void, "void-with-settlement", context.bill.id)
                 )

        assert inspect(reason) =~ "vendor_bill_has_settlements"
        assert counts(tenant.id) == after_payment

        Repo.with_tenant(tenant.id, fn ->
          bill = Repo.get!(VendorBill, context.bill.id)
          assert bill.approval_status == :approved
          assert Decimal.eq?(bill.amount_paid, 100)
        end)
      after
        send(payment.pid, :cancel)
        Task.shutdown(payment, :brutal_kill)
      end
    after
      Repo.with_tenant(tenant.id, fn ->
        Repo.delete_all(
          from(job in Oban.Job,
            where: fragment("?->>'tenant_id' = ?", job.args, ^tenant.id)
          )
        )

        Repo.query!("DELETE FROM tenants WHERE id = $1", [Ecto.UUID.dump!(tenant.id)])
      end)

      TenantContext.clear()
    end
  end

  defp settle_after_release(context, owner) do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    TenantContext.put(context.tenant.id)

    try do
      Repo.transaction(fn ->
        # Keep the tenant selected through COMMIT, when reciprocal-link
        # constraints read the accepted versions and mutations under RLS.
        TenantContext.put(context.tenant.id)

        Repo.one!(
          from(bill in VendorBill, where: bill.id == ^context.bill.id, lock: "FOR UPDATE")
        )

        send(owner, {:bill_locked, self()})

        receive do
          :settle ->
            assert {:ok, result} =
                     BillPaymentWorkflow.process(
                       context.tenant,
                       %{
                         "vendor_id" => context.vendor.id,
                         "amount" => "100",
                         "currency" => "USD",
                         "payment_date" => "2026-07-30",
                         "payment_method" => "ach",
                         "payment_account_id" => context.cash.id,
                         "status" => "completed",
                         "approval_status" => "approved",
                         "allocations" => [
                           %{
                             "allocation_id" => Ecto.UUID.generate(),
                             "bill_id" => context.bill.id,
                             "amount" => "100",
                             "allocated_on" => "2026-07-30"
                           }
                         ]
                       },
                       options(context.actor, :create, "settlement-winner")
                     )

            {:ok, result}

          :cancel ->
            :cancelled
        after
          15_000 -> raise "Timed out waiting to finish settlement"
        end
      end)
      |> Repo.unwrap_transaction()
    after
      TenantContext.clear()
      Sandbox.checkin(Repo)
    end
  end

  defp bill_context(tenant) do
    # Each workflow owns its transaction, as it does after authenticated ingress.
    TenantContext.with(tenant.id, fn ->
      vendor =
        Ledger.create_canonical_vendor!(
          %{
            tenant_id: tenant.id,
            source_system: "manual",
            source_id: Ecto.UUID.generate(),
            name: "Void Race Vendor",
            currency: "USD"
          },
          tenant: tenant.id,
          authorize?: false
        )

      actor =
        Actor.for_api_client(tenant,
          api_client_id: Ecto.UUID.generate(),
          api_client_name: "Void Race Test",
          scopes: ["finance:read", "finance:write"]
        )

      accounts =
        Repo.all(from(account in Account, where: account.tenant_id == ^tenant.id))
        |> Map.new(&{&1.slot, &1})

      expense = Map.fetch!(accounts, "expense")
      cash = Map.fetch!(accounts, "cash")
      source_id = Ecto.UUID.generate()

      assert {:ok, created} =
               VendorBillWorkflow.process(
                 tenant,
                 %{
                   "bill_id" => source_id,
                   "source_id" => source_id,
                   "source_system" => "api",
                   "vendor_id" => vendor.id,
                   "currency" => "USD",
                   "total_amount" => "100",
                   "bill_date" => "2026-07-30",
                   "document_date" => "2026-07-30",
                   "effective_date" => "2026-07-30",
                   "approval_status" => "draft",
                   "status" => "draft",
                   "lines" => [
                     %{
                       "line_key" => "race-line",
                       "line_ref" => "race-line",
                       "account_id" => expense.id,
                       "description" => "Race fixture",
                       "amount" => "100",
                       "quantity" => "1",
                       "unit_amount" => "100",
                       "line_type" => "product"
                     }
                   ]
                 },
                 options(actor, :create, "create-race-bill")
               )

      bill = Repo.with_tenant(tenant.id, fn -> Repo.get!(VendorBill, created.document_id) end)

      assert {:ok, submitted} =
               VendorBillWorkflow.process(
                 tenant,
                 bill,
                 options(actor, :submit, "submit-race-bill", bill.id)
               )

      assert {:ok, approved} =
               VendorBillWorkflow.process(
                 tenant,
                 submitted,
                 options(actor, :approve, "approve-race-bill", bill.id)
               )

      %{tenant: tenant, actor: actor, vendor: vendor, bill: approved, cash: cash}
    end)
  end

  defp options(actor, action, key, target_id \\ nil) do
    provenance = [
      surface: :api,
      action: action,
      idempotency_key: key,
      correlation_id: key,
      executor_id: "vendor-bill-void-concurrency"
    ]

    provenance =
      if target_id, do: Keyword.put(provenance, :target_document_id, target_id), else: provenance

    [
      actor: actor,
      actor_provenance: provenance,
      reactor_async?: false,
      workflow_tracking?: false,
      quarantine?: false
    ]
  end

  defp counts(tenant_id) do
    Repo.with_tenant(tenant_id, fn ->
      %{
        versions:
          Repo.aggregate(
            from(version in CanonicalVersion, where: version.tenant_id == ^tenant_id),
            :count
          ),
        mutations:
          Repo.aggregate(
            from(mutation in CanonicalMutation, where: mutation.tenant_id == ^tenant_id),
            :count
          ),
        payments:
          Repo.aggregate(
            from(payment in BillPayment, where: payment.tenant_id == ^tenant_id),
            :count
          ),
        jobs:
          Repo.aggregate(
            from(job in Oban.Job,
              where: fragment("?->>'tenant_id' = ?", job.args, ^tenant_id)
            ),
            :count
          )
      }
    end)
  end
end
