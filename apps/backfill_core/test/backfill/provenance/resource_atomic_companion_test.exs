# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Provenance.ResourceAtomicCompanionTest do
  use ExUnit.Case, async: true

  alias Backfill.Provenance.{
    BankTransactionMutationCompanion,
    BillPaymentApplication,
    BillPaymentVendorBillChild,
    CreditMemoApplication,
    CreditMemoSourceLink,
    MutationContext,
    OpeningBalanceOccurrence,
    PaymentApplication,
    PaymentLinkApplication,
    RecurringInvoiceOccurrence,
    RecurringVendorBillOccurrence,
    RefundReceiptSourceLink,
    ResourceAtomicCompanion,
    VendorBillPaymentAuthority,
    VendorCreditApplication
  }

  defmodule UnregisteredCompanion do
    @moduledoc false

    defstruct [:evidence]

    def source_evidence(%__MODULE__{evidence: evidence}), do: evidence
    def group_kind(%__MODULE__{}), do: :system
    def prepare_atomic(_companion, _context, _claim), do: {:ok, :prepared}
    def complete_atomic(_companion, _prepared, effect), do: {:ok, effect}
  end

  test "only explicitly registered server companions can extend writer transactions" do
    context =
      MutationContext.for_system(Ecto.UUID.generate(),
        executor_id: "atomic-companion-test",
        executor_version: "v1",
        executor_digest: String.duplicate("a", 64),
        idempotency_scope: "atomic-companion-test",
        idempotency_key: Ecto.UUID.generate()
      )

    evidence = %{"kind" => "unregistered"}

    assert ResourceAtomicCompanion.registered_modules() == [
             BankTransactionMutationCompanion,
             BillPaymentApplication,
             BillPaymentVendorBillChild,
             CreditMemoApplication,
             CreditMemoSourceLink,
             OpeningBalanceOccurrence,
             PaymentApplication,
             PaymentLinkApplication,
             RefundReceiptSourceLink,
             RecurringInvoiceOccurrence,
             RecurringVendorBillOccurrence,
             VendorBillPaymentAuthority,
             VendorCreditApplication
           ]

    assert {:error, :resource_atomic_companion_invalid} =
             ResourceAtomicCompanion.validate(
               %UnregisteredCompanion{evidence: evidence},
               evidence,
               context
             )
  end
end
