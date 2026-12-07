# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.LocalNormalizationHelperDriftTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.LocalNormalizationHelperDrift

  describe "check/2" do
    test "flags exact generic normalization helpers in canonical modules" do
      contents = """
      defmodule Backfill.Contracts.Canonical.CreditMemoStatus do
        def display_status(document), do: document

        defp stringify(nil), do: nil
        defp stringify(status) when is_atom(status), do: Atom.to_string(status)
        defp stringify(status), do: status
      end
      """

      findings =
        LocalNormalizationHelperDrift.check(
          "apps/backfill_core/lib/backfill/contracts/canonical/credit_memo_status.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "local normalization helpers"))
      assert Enum.any?(findings, &String.contains?(&1.message, "stringify"))
    end

    test "flags mixed local normalization helper families" do
      contents = """
      defmodule BackfillWeb.Api.Payments.Projection do
        def project(payment), do: payment

        defp normalize_status(status), do: status
        defp stringify_status(status), do: status
        defp humanize_status(status), do: status
      end
      """

      findings =
        LocalNormalizationHelperDrift.check(
          "apps/backfill_app/lib/backfill_web/controllers/api/payments/projection.ex",
          contents
        )

      assert Enum.any?(findings, &String.contains?(&1.message, "normalize_status"))
      assert Enum.any?(findings, &String.contains?(&1.message, "stringify_status"))
      assert Enum.any?(findings, &String.contains?(&1.message, "humanize_status"))
    end

    test "ignores dedicated utility files" do
      contents = """
      defmodule Backfill.Contracts.Types do
        def serialize(nil), do: nil
        def serialize(value), do: to_string(value)
      end
      """

      findings =
        LocalNormalizationHelperDrift.check(
          "apps/backfill_core/lib/backfill/contracts/types.ex",
          contents
        )

      assert findings == []
    end
  end
end
