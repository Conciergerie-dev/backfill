# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Contracts.CurrencyValidationTest do
  use ExUnit.Case, async: true

  alias Backfill.Contracts.Canonical.Invoice

  test "normalizes lowercase currency codes at the canonical boundary" do
    payload = %{
      "source_id" => "inv-currency-normalization",
      "source_system" => "test",
      "customer_id" => Ecto.UUID.generate(),
      "currency" => " eur ",
      "total_amount" => "10.00"
    }

    assert {:ok, validated} = Invoice.validate(payload, skip_required: true)
    assert validated["currency"] == "EUR"
  end

  test "rejects unknown three-letter codes with a structured field error" do
    assert {:error, %{"currency" => [message]}} =
             Invoice.validate(%{"currency" => "ZZZ"}, skip_required: true)

    assert message =~ "ISO 4217"
  end
end
