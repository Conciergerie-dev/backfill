# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Policies.CurrencyPolicyComplianceTest do
  @moduledoc "Ensures every journal-producing policy pack declares line valuation intent."
  use ExUnit.Case, async: true

  @policy_dir Path.expand("../../../lib/backfill/policies", __DIR__)

  test "every journal-producing policy pack declares valuation basis" do
    missing =
      @policy_dir
      |> Path.join("*_pack.ex")
      |> Path.wildcard()
      |> Enum.filter(fn path ->
        source = File.read!(path)

        String.contains?(source, "%{entry:") and
          not String.contains?(source, "declare_valuation_basis(lines)")
      end)
      |> Enum.map(&Path.basename/1)

    assert missing == [],
           "Policy packs missing explicit currency valuation intent: #{Enum.join(missing, ", ")}"
  end
end
