# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.AccountCodeLookupTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.AccountCodeLookup

  describe "check/2" do
    test "flags filter on account_code ==" do
      contents = """
      defmodule TestService do
        def find_account(code) do
          Account |> Ash.Query.filter(account_code == ^code) |> Ash.read!()
        end
      end
      """

      findings =
        AccountCodeLookup.check("apps/backfill_core/lib/backfill/services/test.ex", contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF004"
      assert hd(findings).severity == :error
    end

    test "excludes report files" do
      contents = """
      defmodule Report do
        def render(code) do
          Account |> Ash.Query.filter(account_code == ^code) |> Ash.read!()
        end
      end
      """

      findings =
        AccountCodeLookup.check(
          "apps/backfill_core/lib/backfill/reports/balance_sheet.ex",
          contents
        )

      assert findings == []
    end

    test "passes when filtering by account_id" do
      contents = """
      defmodule TestService do
        def find_account(id) do
          Account |> Ash.Query.filter(account_id == ^id) |> Ash.read!()
        end
      end
      """

      findings =
        AccountCodeLookup.check("apps/backfill_core/lib/backfill/services/test.ex", contents)

      assert findings == []
    end

    test "ignores pattern matching on account_code in function heads" do
      contents = """
      defmodule Display do
        def display_account(%{account_code: code, account_name: name}) do
          "\#{code} · \#{name}"
        end
      end
      """

      findings =
        AccountCodeLookup.check("apps/backfill_core/lib/backfill/services/display.ex", contents)

      assert findings == []
    end

    test "ignores struct field assignment with account_code" do
      contents = """
      defmodule Categorizer do
        def categorize(expense, account_id, account_code) do
          Finance.categorize_expense(
            expense,
            %{expense_account_id: account_id, expense_account_code: account_code},
            tenant: tenant.id
          )
        end
      end
      """

      findings =
        AccountCodeLookup.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end
  end
end
