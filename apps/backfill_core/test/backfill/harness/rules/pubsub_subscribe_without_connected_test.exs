# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.PubsubSubscribeWithoutConnectedTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.PubsubSubscribeWithoutConnected

  @live_path "apps/backfill_app/lib/backfill_web/live/dashboard_live.ex"
  @non_live_path "apps/backfill_core/lib/backfill/services/notifier.ex"

  describe "check/2" do
    test "flags PubSub.subscribe in mount without connected?" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          BackfillWeb.Endpoint.PubSub.subscribe("updates")
          {:ok, socket}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF015"
      assert hd(findings).severity == :error
      assert hd(findings).message =~ "PubSub.subscribe"
    end

    test "flags multiple subscribes without guard" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          PubSub.subscribe("topic1")
          PubSub.subscribe("topic2")
          {:ok, socket}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)
      assert length(findings) == 2
    end

    test "passes inside if connected?(socket) do ... end block" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          if connected?(socket) do
            PubSub.subscribe("updates")
          end

          {:ok, socket}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)
      assert findings == []
    end

    test "passes inside if connected?(socket) && tenant do ... end block" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          if connected?(socket) && socket.assigns[:tenant] do
            PubSub.subscribe("updates")
          end

          {:ok, socket}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)
      assert findings == []
    end

    test "flags subscribe outside connected? block when block exists for something else" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          if connected?(socket) do
            start_timer()
          end

          PubSub.subscribe("updates")
          {:ok, socket}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).message =~ "PubSub.subscribe"
    end

    test "passes for non-LiveView file" do
      contents = """
      defmodule Notifier do
        def notify(topic) do
          PubSub.subscribe(topic)
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@non_live_path, contents)
      assert findings == []
    end

    test "passes when subscribe is in handle_event (not mount)" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          {:ok, socket}
        end

        def handle_event("subscribe", _params, socket) do
          PubSub.subscribe("updates")
          {:noreply, socket}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)
      assert findings == []
    end

    test "passes when subscribe is in separate helper function" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          {:ok, socket}
        end

        defp setup_subscriptions(socket) do
          PubSub.subscribe("updates")
          socket
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)
      assert findings == []
    end

    test "passes when no subscribe in mount" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          {:ok, assign(socket, :count, 0)}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)
      assert findings == []
    end

    test "skips comment lines" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          # PubSub.subscribe("updates")
          {:ok, socket}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)
      assert findings == []
    end

    test "does NOT treat unless connected?(socket) as a guard" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          unless connected?(socket) do
            assign(socket, :loading, true)
          end

          PubSub.subscribe("updates")
          {:ok, socket}
        end
      end
      """

      findings = PubsubSubscribeWithoutConnected.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF015"
    end
  end
end
