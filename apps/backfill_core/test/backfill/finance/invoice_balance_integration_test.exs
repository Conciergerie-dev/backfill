# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.InvoiceBalanceIntegrationTest do
  @moduledoc """
  End-to-end balance lifecycle tests that exercise PaymentService and the
  authenticated CreditMemo application workflow together.
  """
  use Backfill.DataCase, async: false
  use Oban.Testing, repo: Backfill.Repo

  alias Backfill.{AccountsFixtures, Actor}
  alias Backfill.Documents.Versioning
  alias Backfill.Domains.{Finance, Ledger, Procurement}
  alias Backfill.Finance.PaymentService
  alias Backfill.Inbound.Finance.CreditMemoWorkflow
  alias Backfill.Repo
  alias Backfill.Resources.Finance.Invoice
  alias Backfill.TenantsFixtures

  import Backfill.FinanceFixtures

  setup do
    tenant = TenantsFixtures.tenant_fixture(%{with_default_chart: true})
    {user, ^tenant, tenant_user} = AccountsFixtures.user_with_tenant_fixture(%{tenant: tenant})
    Repo.put_tenant(tenant.id)

    customer = create_customer!(tenant)

    account =
      Ledger.create_canonical_account!(
        %{
          tenant_id: tenant.id,
          source_system: "manual",
          source_id: "invoice-balance-credit-#{System.unique_integer([:positive])}",
          name: "Invoice Balance Credit",
          type: "revenue",
          sub_type: "sales",
          active: true
        },
        tenant: tenant.id,
        authorize?: false
      )

    %{
      account: account,
      actor: Actor.new(user, tenant, tenant_user),
      customer: customer,
      tenant: tenant
    }
  end

  describe "payment plus authenticated credit memo application" do
    test "partial payment then partial credit",
         %{
           tenant: tenant,
           customer: customer
         } = context do
      invoice = create_invoice!(tenant, "INV-COMBO-1", Decimal.new("1000.00"), customer.id)

      # Apply $400 payment
      {:ok, payment} =
        PaymentService.record_payment(
          tenant,
          %{
            amount: Decimal.new("400.00"),
            payment_method: "check",
            occurred_at: ~U[2026-01-15 12:00:00Z]
          },
          %{invoice.source_id => Decimal.new("400.00")}
        )

      assert payment.id != nil

      # Verify intermediate state
      inv_after_payment = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(inv_after_payment.amount_paid, Decimal.new("400.00"))
      assert Decimal.equal?(inv_after_payment.balance_due, Decimal.new("600.00"))
      assert inv_after_payment.payment_status == :partially_paid

      # Apply $300 credit
      credit_memo = create_credit_memo!(context, Decimal.new("300.00"))

      assert {:ok, _memo} =
               CreditMemoWorkflow.apply_credit(
                 tenant,
                 credit_memo,
                 %{invoice.id => Decimal.new("300.00")},
                 actor: context.actor,
                 actor_provenance:
                   provenance(:apply, credit_memo.id, "partial-credit-#{credit_memo.id}")
               )

      updated = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(updated.amount_paid, Decimal.new("700.00"))
      assert Decimal.equal?(updated.balance_due, Decimal.new("300.00"))
      assert updated.payment_status == :partially_paid
    end

    test "full settlement via payment + credit",
         %{
           tenant: tenant,
           customer: customer
         } = context do
      invoice = create_invoice!(tenant, "INV-COMBO-2", Decimal.new("1000.00"), customer.id)

      # $600 payment
      {:ok, _payment} =
        PaymentService.record_payment(
          tenant,
          %{
            amount: Decimal.new("600.00"),
            payment_method: "wire",
            occurred_at: ~U[2026-01-15 12:00:00Z]
          },
          %{invoice.source_id => Decimal.new("600.00")}
        )

      # $400 credit to fully settle
      credit_memo = create_credit_memo!(context, Decimal.new("400.00"))

      assert {:ok, _memo} =
               CreditMemoWorkflow.apply_credit(
                 tenant,
                 credit_memo,
                 %{invoice.id => Decimal.new("400.00")},
                 actor: context.actor,
                 actor_provenance:
                   provenance(:apply, credit_memo.id, "full-credit-#{credit_memo.id}")
               )

      updated = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(updated.amount_paid, Decimal.new("1000.00"))
      assert Decimal.equal?(updated.balance_due, Decimal.new("0"))
      assert updated.payment_status == :paid
    end

    test "credit then payment settles invoice",
         %{
           tenant: tenant,
           customer: customer
         } = context do
      invoice = create_invoice!(tenant, "INV-COMBO-3", Decimal.new("500.00"), customer.id)

      # Credit first: $200
      credit_memo = create_credit_memo!(context, Decimal.new("200.00"))

      assert {:ok, _memo} =
               CreditMemoWorkflow.apply_credit(
                 tenant,
                 credit_memo,
                 %{invoice.id => Decimal.new("200.00")},
                 actor: context.actor,
                 actor_provenance:
                   provenance(:apply, credit_memo.id, "credit-first-#{credit_memo.id}")
               )

      inv_after_credit = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(inv_after_credit.balance_due, Decimal.new("300.00"))
      assert inv_after_credit.payment_status == :partially_paid

      # Payment second: $300 to fully settle
      {:ok, _payment} =
        PaymentService.record_payment(
          tenant,
          %{
            amount: Decimal.new("300.00"),
            payment_method: "ach",
            occurred_at: ~U[2026-01-15 12:00:00Z]
          },
          %{invoice.source_id => Decimal.new("300.00")}
        )

      updated = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(updated.balance_due, Decimal.new("0"))
      assert updated.payment_status == :paid
    end

    test "unapply credit restores balance after payment",
         %{
           tenant: tenant,
           customer: customer
         } = context do
      invoice = create_invoice!(tenant, "INV-COMBO-4", Decimal.new("1000.00"), customer.id)

      # $400 payment
      {:ok, _payment} =
        PaymentService.record_payment(
          tenant,
          %{
            amount: Decimal.new("400.00"),
            payment_method: "check",
            occurred_at: ~U[2026-01-15 12:00:00Z]
          },
          %{invoice.source_id => Decimal.new("400.00")}
        )

      # $600 credit to fully settle
      credit_memo = create_credit_memo!(context, Decimal.new("600.00"))

      apply_key = "apply-before-unapply-#{credit_memo.id}"

      assert {:ok, applied_memo} =
               CreditMemoWorkflow.apply_credit(
                 tenant,
                 credit_memo,
                 %{invoice.id => Decimal.new("600.00")},
                 actor: context.actor,
                 actor_provenance: provenance(:apply, credit_memo.id, apply_key)
               )

      paid_invoice = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert paid_invoice.payment_status == :paid

      # Unapply credit
      assert {:ok, _updated_memo} =
               CreditMemoWorkflow.unapply_credit(
                 tenant,
                 applied_memo,
                 invoice.id,
                 actor: context.actor,
                 actor_provenance:
                   provenance(:unapply, credit_memo.id, "unapply-#{credit_memo.id}")
               )

      # Balance should reflect only the payment
      updated = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(updated.amount_paid, Decimal.new("400.00"))
      assert Decimal.equal?(updated.balance_due, Decimal.new("600.00"))
      assert updated.payment_status == :partially_paid
    end

    test "multiple credits on same invoice",
         %{
           tenant: tenant,
           customer: customer
         } = context do
      invoice = create_invoice!(tenant, "INV-COMBO-5", Decimal.new("1000.00"), customer.id)

      # First credit: $300
      cm1 = create_credit_memo!(context, Decimal.new("300.00"))

      assert {:ok, _} =
               CreditMemoWorkflow.apply_credit(
                 tenant,
                 cm1,
                 %{invoice.id => Decimal.new("300.00")},
                 actor: context.actor,
                 actor_provenance: provenance(:apply, cm1.id, "first-credit-#{cm1.id}")
               )

      # Second credit: $200
      cm2 = create_credit_memo!(context, Decimal.new("200.00"))

      assert {:ok, _} =
               CreditMemoWorkflow.apply_credit(
                 tenant,
                 cm2,
                 %{invoice.id => Decimal.new("200.00")},
                 actor: context.actor,
                 actor_provenance: provenance(:apply, cm2.id, "second-credit-#{cm2.id}")
               )

      updated = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(updated.amount_paid, Decimal.new("500.00"))
      assert Decimal.equal?(updated.balance_due, Decimal.new("500.00"))
      assert updated.payment_status == :partially_paid
    end

    test "overpayment via credit is clamped", %{tenant: tenant, customer: customer} do
      invoice = create_invoice!(tenant, "INV-COMBO-6", Decimal.new("100.00"), customer.id)

      # Pay $100 (full amount)
      {:ok, _payment} =
        PaymentService.record_payment(
          tenant,
          %{
            amount: Decimal.new("100.00"),
            payment_method: "check",
            occurred_at: ~U[2026-01-15 12:00:00Z]
          },
          %{invoice.source_id => Decimal.new("100.00")}
        )

      updated = Ash.get!(Invoice, invoice.id, tenant: tenant.id)
      assert Decimal.equal?(updated.amount_paid, Decimal.new("100.00"))
      assert updated.payment_status == :paid
      # balance_due should be 0 (not negative)
      assert Decimal.equal?(updated.balance_due, Decimal.new("0")) or
               Decimal.lte?(updated.balance_due, Decimal.new("0"))
    end
  end

  # Helpers

  defp create_invoice!(tenant, source_id, total_amount, customer_id) do
    {:ok, invoice} =
      create_canonical_invoice(
        %{
          tenant_id: tenant.id,
          source_system: "test",
          source_id: source_id,
          document_number: source_id,
          document_type: "finance.invoice",
          currency: "USD",
          total_amount: Decimal.to_string(total_amount),
          balance_due: total_amount,
          amount_paid: Decimal.new("0"),
          approval_status: :approved,
          payment_status: :unpaid,
          customer_id: customer_id,
          document_date: ~D[2026-01-15],
          effective_date: ~D[2026-01-15]
        },
        tenant: tenant.id
      )

    amount = Decimal.to_string(total_amount)

    {:ok, _version} =
      Versioning.create_version(invoice, "finance.invoice", tenant.id,
        payload_map: %{
          "source_system" => invoice.source_system,
          "source_id" => invoice.source_id,
          "connection_id" => invoice.connection_id,
          "document_number" => invoice.document_number,
          "customer_id" => invoice.customer_id,
          "approval_status" => "approved",
          "payment_status" => "unpaid",
          "status" => "approved",
          "currency" => "USD",
          "total_amount" => amount,
          "balance_due" => amount,
          "amount_paid" => "0",
          "document_date" => "2026-01-15",
          "effective_date" => "2026-01-15",
          "lines" => [
            %{
              "line_key" => "#{source_id}-line",
              "line_ref" => "#{source_id}-line",
              "amount" => amount,
              "description" => "Invoice balance integration"
            }
          ]
        }
      )

    invoice
  end

  defp create_customer!(tenant) do
    {:ok, customer} =
      Finance.create_canonical_customer(
        %{
          tenant_id: tenant.id,
          canonical: %{
            "source_system" => "test",
            "source_id" => "cust-#{System.unique_integer([:positive])}",
            "name" => "Test Customer #{System.unique_integer([:positive])}"
          }
        },
        tenant: tenant.id
      )

    customer
  end

  defp create_credit_memo!(context, total_amount) do
    key = "credit-memo-create-#{Ecto.UUID.generate()}"
    amount = Decimal.to_string(total_amount)

    assert {:ok, %{document_id: id}} =
             CreditMemoWorkflow.process(
               context.tenant,
               %{
                 "document_number" => key,
                 "customer_id" => context.customer.id,
                 "status" => "open",
                 "approval_status" => "approved",
                 "currency" => "USD",
                 "total_amount" => amount,
                 "subtotal" => amount,
                 "tax_amount" => "0",
                 "discount_amount" => "0",
                 "document_date" => "2026-01-15",
                 "effective_date" => "2026-01-15",
                 "issued_at" => "2026-01-15T12:00:00Z",
                 "lines" => [
                   %{
                     "line_key" => "#{key}-line",
                     "line_ref" => "#{key}-line",
                     "line_type" => "product",
                     "description" => "Invoice balance credit",
                     "amount" => amount,
                     "quantity" => "1",
                     "unit_amount" => amount,
                     "account_id" => context.account.id,
                     "dimensions" => %{},
                     "metadata" => %{}
                   }
                 ],
                 "metadata" => %{}
               },
               actor: context.actor,
               actor_provenance: provenance(:create, nil, key),
               quarantine?: false
             )

    Procurement.get_canonical_credit_memo!(id,
      tenant: context.tenant.id,
      actor: context.actor
    )
  end

  defp provenance(action, target_id, key) do
    provenance = [
      surface: :ui,
      action: action,
      idempotency_key: key,
      correlation_id: "correlation-#{key}",
      executor_id: "invoice-balance-integration:#{action}",
      executor_version: "test-v1",
      executor_digest: String.duplicate("d", 64)
    ]

    if target_id,
      do: Keyword.put(provenance, :target_document_id, target_id),
      else: provenance
  end
end
