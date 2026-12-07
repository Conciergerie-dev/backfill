# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Inbound.Finance.LinkedDocumentFactoryTest do
  use ExUnit.Case, async: true

  alias Backfill.Inbound.Finance.LinkedDocumentFactory

  test "direct canonical creation is retired without authenticated posting authority" do
    assert {:error, :linked_document_factory_retired} =
             LinkedDocumentFactory.create_for_transaction(%{}, %{})
  end

  test "document type labels remain read-only compatibility metadata" do
    assert LinkedDocumentFactory.document_type_for("expense") == :expense
    assert LinkedDocumentFactory.document_type_for("credit_card_charge") == :expense
    assert LinkedDocumentFactory.document_type_for("bank_fee") == :expense
    assert LinkedDocumentFactory.document_type_for("deposit") == :deposit
    assert LinkedDocumentFactory.document_type_for("credit_card_payment") == :bank_transfer
    assert LinkedDocumentFactory.document_type_for("transfer_in") == :bank_transfer
    assert LinkedDocumentFactory.document_type_for("transfer_out") == :bank_transfer
    assert is_nil(LinkedDocumentFactory.document_type_for("other"))
  end
end
