# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.VendorBillPaymentAuthorityTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.{
    Digest,
    MutationContext,
    MutationEventContext,
    VendorBillPaymentAuthority
  }

  alias Backfill.Provenance.Codecs.VendorBill, as: VendorBillCodec
  alias Backfill.Provenance.Specs.VendorBill, as: VendorBillSpec
  alias Backfill.Resources.CanonicalMutation

  @tenant_id "10000000-0000-0000-0000-000000000001"
  @root_mutation_id "20000000-0000-0000-0000-000000000001"
  @root_document_id "30000000-0000-0000-0000-000000000001"
  @target_document_id "40000000-0000-0000-0000-000000000001"
  @application_id "50000000-0000-0000-0000-000000000001"

  test "authenticates exact causal links, target, action, and reciprocal payment evidence" do
    context = context()
    payload = payload()
    locator = VendorBillCodec.target_locator!(payload)
    root = root_mutation()

    authority =
      VendorBillPaymentAuthority.new(
        context,
        root,
        @target_document_id,
        locator,
        @application_id
      )

    assert {:ok, ^authority} =
             VendorBillPaymentAuthority.prepare_atomic(
               authority,
               context,
               claim(context, payload, locator)
             )

    payment_state =
      authority.source_evidence["state"]
      |> Map.merge(%{
        "amount_paid" => "25",
        "amount_remaining" => "75",
        "payment_status" => "partially_paid",
        "vendor_id" => "60000000-0000-0000-0000-000000000001",
        "vendor_bill_amount" => "100"
      })

    child =
      struct(CanonicalMutation, %{
        id: Ecto.UUID.generate(),
        tenant_id: @tenant_id,
        document_id: @target_document_id,
        document_type: VendorBillSpec.document_type(),
        causation_mutation_id: @root_mutation_id,
        root_mutation_id: @root_mutation_id,
        command: %{
          "payment_evidence" => %{
            "digest" => Digest.component("vendor-bill-payment-evidence", payment_state),
            "kind" => "vendor_bill_payment",
            "schema_version" => 1,
            "state" => payment_state
          }
        }
      })

    effect = %{mutation: child}

    assert {:ok, ^effect} =
             VendorBillPaymentAuthority.complete_atomic(authority, authority, effect)
  end

  test "rejects chronology-only or payload-only causation claims" do
    context = context()
    payload = payload()
    locator = VendorBillCodec.target_locator!(payload)

    authority =
      VendorBillPaymentAuthority.new(
        context,
        root_mutation(),
        @target_document_id,
        locator,
        @application_id
      )

    forged_event =
      MutationEventContext.new!(context,
        event_idempotency_key: "forged",
        group_ordinal: 2,
        causation_mutation_id: Ecto.UUID.generate(),
        root_mutation_id: @root_mutation_id
      )

    forged_claim =
      claim(context, payload, locator)
      |> Map.put(:event, forged_event)

    assert {:error, :vendor_bill_payment_causation_mismatch} =
             VendorBillPaymentAuthority.prepare_atomic(authority, context, forged_claim)

    assert {:error, :vendor_bill_payment_target_locator_mismatch} =
             VendorBillPaymentAuthority.prepare_atomic(
               authority,
               context,
               claim(context, payload, %{
                 "connection_id" => nil,
                 "source_system" => "forged",
                 "source_id" => "forged"
               })
             )
  end

  defp context do
    MutationContext.for_system(@tenant_id,
      executor_id: "vendor-credit-application-test",
      executor_version: "v1",
      executor_digest: String.duplicate("a", 64),
      idempotency_scope: "vendor-credit-application-test",
      idempotency_key: "command-1",
      accepted_at: ~U[2026-07-30 12:00:00.000000Z]
    )
  end

  defp root_mutation do
    struct(CanonicalMutation, %{
      id: @root_mutation_id,
      tenant_id: @tenant_id,
      document_id: @root_document_id,
      document_type: "finance.vendor_credit"
    })
  end

  defp claim(context, payload, locator) do
    event =
      MutationEventContext.new!(context,
        event_idempotency_key: "child",
        group_ordinal: 2,
        causation_mutation_id: @root_mutation_id,
        root_mutation_id: @root_mutation_id
      )

    %{
      event: event,
      input_payload: payload,
      opts: [
        command_action: :update_payment_balance,
        semantic_action: :update_payment_balance
      ],
      spec: VendorBillSpec,
      target_locator: locator
    }
  end

  defp payload do
    %{
      "source_system" => "api",
      "source_id" => "bill-1",
      "connection_id" => "70000000-0000-0000-0000-000000000001",
      "vendor_id" => "60000000-0000-0000-0000-000000000001",
      "currency" => "USD",
      "total_amount" => "100",
      "amount_paid" => "25",
      "amount_remaining" => "75",
      "payment_status" => "partially_paid",
      "document_date" => "2026-07-30",
      "effective_date" => "2026-07-30",
      "bill_date" => "2026-07-30",
      "lines" => []
    }
  end
end
