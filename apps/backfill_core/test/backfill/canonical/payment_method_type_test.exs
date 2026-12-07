# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Canonical.PaymentMethodTypeTest do
  use ExUnit.Case, async: true

  alias Backfill.Canonical.PaymentMethodType

  test "normalizes common legacy payment method strings" do
    assert PaymentMethodType.normalize("card") == "credit_card"
    assert PaymentMethodType.normalize("Credit Card") == "credit_card"
    assert PaymentMethodType.normalize("us_bank_account") == "ach"
    assert PaymentMethodType.normalize("ACH") == "ach"
    assert PaymentMethodType.normalize("wire transfer") == "wire"
    assert PaymentMethodType.normalize("cheque") == "check"
    assert PaymentMethodType.normalize("cash") == "cash"
  end

  test "falls back to other for non-empty unknown methods" do
    assert PaymentMethodType.normalize("paypal") == "other"
  end

  test "leaves empty payment method type absent" do
    assert PaymentMethodType.normalize(nil) == nil
    assert PaymentMethodType.normalize("") == nil
  end
end
