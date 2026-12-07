# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.AuthorizeFalseInWebTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.AuthorizeFalseInWeb

  describe "check/2" do
    test "flags authorize?: false near a mutation" do
      contents = """
      defmodule TestLive do
        def handle_event("delete", _, socket) do
          Ash.destroy!(record, authorize?: false)
        end
      end
      """

      findings =
        AuthorizeFalseInWeb.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF001"
      assert hd(findings).severity == :error
    end

    test "ignores authorize?: false near reads" do
      contents = """
      defmodule TestLive do
        def mount(_, _, socket) do
          items = Ash.read!(query, authorize?: false)
          {:ok, assign(socket, items: items)}
        end
      end
      """

      findings =
        AuthorizeFalseInWeb.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end

    test "flags soft_delete with authorize?: false" do
      contents = """
      defmodule FilesLive do
        def handle_event("delete", _, socket) do
          Finance.soft_delete_document(doc, authorize?: false, tenant: tenant)
        end
      end
      """

      findings =
        AuthorizeFalseInWeb.check("apps/backfill_app/lib/backfill_web/live/files.ex", contents)

      assert length(findings) == 1
    end

    test "skips comment lines" do
      contents = """
      defmodule TestLive do
        # Ash.destroy!(record, authorize?: false)
      end
      """

      findings =
        AuthorizeFalseInWeb.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end

    test "ignores read_one with authorize?: false even near mutations" do
      contents = """
      defmodule BillLive do
        defp persist_bill_lines(tenant_id, bill, lines) do
          case CanonicalVersion
               |> Ash.Query.for_read(:get_latest_for_document, %{document_id: bill.id})
               |> Ash.read_one(tenant: tenant_id, authorize?: false) do
            {:ok, %{id: version_id}} ->
              LinesPersistence.delete_lines_for_version(version_id, tenant_id)
          end
        end
      end
      """

      findings =
        AuthorizeFalseInWeb.check(
          "apps/backfill_app/lib/backfill_web/live/canonical/vendor_bill_live.ex",
          contents
        )

      assert findings == []
    end

    test "flags for_create with authorize?: false" do
      contents = """
      defmodule McpTool do
        def run(args) do
          changeset = Ash.Changeset.for_create(Resource, :create, args, authorize?: false)
          Ash.create!(changeset)
        end
      end
      """

      findings =
        AuthorizeFalseInWeb.check(
          "apps/backfill_app/lib/backfill_web/mcp/tools/test.ex",
          contents
        )

      assert length(findings) == 1
    end
  end
end
