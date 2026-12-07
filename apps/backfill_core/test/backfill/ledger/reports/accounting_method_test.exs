# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Ledger.Reports.AccountingMethodTest do
  use ExUnit.Case, async: true

  alias Backfill.Ledger.Reports.{
    BalanceSheet,
    CashFlowStatement,
    IncomeStatement,
    IncomeStatementByDimension
  }

  test "all financial statement generators reject unsupported bases before querying data" do
    tenant_id = Ecto.UUID.generate()

    for method <- [:cash, "cash", :unknown] do
      opts = [accounting_method: method]

      for generate <- [
            fn -> IncomeStatement.generate(tenant_id, ~D[2026-01-01], ~D[2026-01-31], opts) end,
            fn -> BalanceSheet.generate(tenant_id, ~D[2026-01-31], opts) end,
            fn -> CashFlowStatement.generate(tenant_id, ~D[2026-01-01], ~D[2026-01-31], opts) end,
            fn ->
              IncomeStatementByDimension.generate(
                tenant_id,
                ~D[2026-01-01],
                ~D[2026-01-31],
                "class",
                opts
              )
            end
          ] do
        assert_raise ArgumentError, ~r/Only accrual-basis/, generate
      end
    end
  end
end
