# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.MissingActorInWebTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.MissingActorInWeb

  describe "check/2" do
    test "flags Ash.create! without actor:" do
      contents = """
      defmodule TestLive do
        def handle_event("save", params, socket) do
          Ash.create!(changeset)
        end
      end
      """

      findings =
        MissingActorInWeb.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF002"
      assert hd(findings).severity == :warning
    end

    test "passes when actor: is present nearby" do
      contents = """
      defmodule TestLive do
        def handle_event("save", params, socket) do
          Ash.create!(changeset, actor: socket.assigns[:actor])
        end
      end
      """

      findings =
        MissingActorInWeb.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end

    test "passes when # system operation comment is present" do
      contents = """
      defmodule TestLive do
        def handle_event("save", params, socket) do
          # system operation
          Ash.create!(changeset)
        end
      end
      """

      findings =
        MissingActorInWeb.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end

    test "skips comment lines" do
      contents = """
      defmodule TestLive do
        # Ash.create!(changeset)
      end
      """

      findings =
        MissingActorInWeb.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end

    test "passes when actor: is in a multi-line keyword list" do
      contents = """
      defmodule TestLive do
        defp update_bill(tenant, bill, params, actor) do
          case Ash.update(
                 bill,
                 %{
                   vendor_id: params["vendor_id"],
                   document_number: params["document_number"],
                   total_amount: total_amount,
                   currency: params["currency"] || "USD",
                   bill_date: bill_date,
                   due_date: due_date,
                   approval_status: :draft
                 },
                 tenant: tenant.id,
                 actor: actor
               ) do
            {:ok, bill} -> {:ok, bill}
            error -> error
          end
        end
      end
      """

      findings =
        MissingActorInWeb.check("apps/backfill_app/lib/backfill_web/live/test.ex", contents)

      assert findings == []
    end
  end
end
