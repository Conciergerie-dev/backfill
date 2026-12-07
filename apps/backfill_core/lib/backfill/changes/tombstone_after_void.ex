# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Changes.TombstoneAfterVoid do
  @moduledoc """
  Ash change that creates a tombstone CanonicalVersion and reverses active
  journal entries after a document is voided.

  Attach to any `:void` update action so callers don't need to manually
  call `Tombstone.create_and_reverse/4`.

  ## Options

    * `:document_type` (required) — e.g. `"finance.bank_transfer"`, `"finance.expense"`
  """
  use Ash.Resource.Change

  require Logger

  alias Backfill.Documents.Tombstone
  alias Backfill.Provenance.GlMutationRegistry

  @impl true
  def change(changeset, opts, context) do
    document_type = Keyword.fetch!(opts, :document_type)
    actor = Map.get(context, :actor)

    Ash.Changeset.after_action(changeset, fn action_changeset, record ->
      handle_after_action(action_changeset, record, document_type, actor)
    end)
  end

  defp handle_after_action(
         %{context: %{provenance_expense_writer?: true}},
         record,
         "finance.expense",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_invoice_writer?: true}},
         record,
         "finance.invoice",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_payment_writer?: true}},
         record,
         "payment",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_bill_payment_writer?: true}},
         record,
         "bill_payment",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_credit_memo_writer?: true}},
         record,
         "credit_memo",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_sales_receipt_writer?: true}},
         record,
         "finance.sales_receipt",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_vendor_bill_writer?: true}},
         record,
         "finance.vendor_bill",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_vendor_credit_writer?: true}},
         record,
         "finance.vendor_credit",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_refund_receipt_writer?: true}},
         record,
         "refund_receipt",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_deposit_writer?: true}},
         record,
         "finance.deposit",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(
         %{context: %{provenance_bank_transfer_writer?: true}},
         record,
         "finance.bank_transfer",
         _actor
       ),
       do: {:ok, record}

  defp handle_after_action(_action_changeset, record, document_type, actor) do
    if registered_gl_document_type?(document_type) do
      {:error, :authenticated_gl_tombstone_context_required}
    else
      tenant_id = record.tenant_id

      case Tombstone.create_and_reverse(record.id, document_type, tenant_id, "Document voided",
             actor: actor
           ) do
        {:ok, _version} ->
          {:ok, record}

        {:error, reason} ->
          Logger.error("TombstoneAfterVoid failed",
            document_id: record.id,
            document_type: document_type,
            reason: inspect(reason)
          )

          {:error, reason}
      end
    end
  end

  defp registered_gl_document_type?(document_type) do
    Enum.any?(GlMutationRegistry.resources(), &(document_type in &1.document_types))
  end
end
