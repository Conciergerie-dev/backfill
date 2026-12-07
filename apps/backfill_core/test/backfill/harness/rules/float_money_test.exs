# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.FloatMoneyTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.FloatMoney

  describe "check/2" do
    test "flags :float in a file with money terms" do
      contents = """
      defmodule BadResource do
        attribute :amount, :float
      end
      """

      findings =
        FloatMoney.check("apps/backfill_core/lib/backfill/resources/payment.ex", contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF005"
      assert hd(findings).severity == :error
    end

    test "passes when :float is in a non-money file" do
      contents = """
      defmodule GeoResource do
        attribute :latitude, :float
        attribute :longitude, :float
      end
      """

      findings =
        FloatMoney.check("apps/backfill_core/lib/backfill/resources/location.ex", contents)

      assert findings == []
    end

    test "passes when no :float is present" do
      contents = """
      defmodule PaymentResource do
        attribute :amount, :decimal
      end
      """

      findings =
        FloatMoney.check("apps/backfill_core/lib/backfill/resources/payment.ex", contents)

      assert findings == []
    end

    test "passes when :float is for non-money field in file with money terms" do
      contents = """
      defmodule CorrectionResource do
        attribute :amount, :decimal
        attribute :confidence, :float
      end
      """

      findings =
        FloatMoney.check("apps/backfill_core/lib/backfill/resources/correction.ex", contents)

      assert findings == []
    end

    test "skips :float inside doc blocks" do
      contents = """
      defmodule Sdk do
        @moduledoc \"""
        - `:float` - Decimal number for amount
        \"""
      end
      """

      findings = FloatMoney.check("apps/backfill_core/lib/backfill/extensions/sdk.ex", contents)
      assert findings == []
    end

    test "skips comment lines" do
      contents = """
      defmodule PaymentResource do
        # attribute :amount, :float
        attribute :amount, :decimal
      end
      """

      findings =
        FloatMoney.check("apps/backfill_core/lib/backfill/resources/payment.ex", contents)

      assert findings == []
    end
  end
end
