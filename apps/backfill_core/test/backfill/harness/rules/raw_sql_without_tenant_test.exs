# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.RawSqlWithoutTenantTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.RawSqlWithoutTenant

  describe "check/2" do
    test "flags Repo.query without tenant context" do
      contents = """
      defmodule DangerousQuery do
        def run do
          Repo.query("SELECT * FROM accounts")
        end
      end
      """

      findings =
        RawSqlWithoutTenant.check("apps/backfill_core/lib/backfill/services/test.ex", contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF006"
      assert hd(findings).severity == :warning
    end

    test "passes when file has Repo.with_tenant" do
      contents = """
      defmodule SafeQuery do
        def run(tenant_id) do
          Repo.with_tenant(tenant_id, fn ->
            Repo.query("SELECT * FROM accounts")
          end)
        end
      end
      """

      findings =
        RawSqlWithoutTenant.check("apps/backfill_core/lib/backfill/services/test.ex", contents)

      assert findings == []
    end

    test "passes when file has with_rls" do
      contents = """
      defmodule SafeQuery do
        def with_rls(tenant_id, fun) do
          Repo.put_tenant(tenant_id)
          fun.()
        end

        def run(tenant_id) do
          with_rls(tenant_id, fn ->
            Repo.all(query)
          end)
        end
      end
      """

      findings =
        RawSqlWithoutTenant.check("apps/backfill_core/lib/backfill/services/test.ex", contents)

      assert findings == []
    end

    test "excludes migration files" do
      contents = """
      defmodule Migration do
        def change do
          Repo.query("ALTER TABLE accounts ADD COLUMN foo text")
        end
      end
      """

      findings =
        RawSqlWithoutTenant.check("apps/backfill_core/priv/repo/migrations/001.ex", contents)

      assert findings == []
    end

    test "excludes test files" do
      contents = """
      defmodule TestHelper do
        def setup do
          Repo.query("DELETE FROM accounts")
        end
      end
      """

      findings = RawSqlWithoutTenant.check("apps/backfill_core/test/support/helper.ex", contents)
      assert findings == []
    end
  end
end
