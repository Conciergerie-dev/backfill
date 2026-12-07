# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.LinkedDocumentFactory do
  @moduledoc """
  Retired compatibility surface for pre-provenance bank posting.

  Creating or updating GL-posting resources from BankTransaction chronology is
  forbidden. `BankTransactionMutationService` selects a registered workflow from
  explicit command authority and binds it to an immutable attempt instead.
  """

  @expense_types ~w(expense credit_card_charge credit_card_credit bank_fee refund)
  @deposit_types ~w(deposit)
  @transfer_types ~w(credit_card_payment transfer_in transfer_out)

  def create_for_transaction(_transaction, _tenant),
    do: {:error, :linked_document_factory_retired}

  def document_type_for(type) when type in @expense_types, do: :expense
  def document_type_for(type) when type in @deposit_types, do: :deposit
  def document_type_for(type) when type in @transfer_types, do: :bank_transfer
  def document_type_for(_type), do: nil
end
