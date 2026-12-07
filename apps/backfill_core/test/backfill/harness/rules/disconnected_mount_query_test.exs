# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.Rules.DisconnectedMountQueryTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.Rules.DisconnectedMountQuery

  @live_path "apps/backfill_app/lib/backfill_web/live/dashboard_live.ex"
  @non_live_path "apps/backfill_core/lib/backfill/workers/sync_worker.ex"

  describe "check/2" do
    test "flags Ash.read! in mount without connected?" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          accounts = Ash.read!(Account)
          {:ok, assign(socket, :accounts, accounts)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF014"
      assert hd(findings).severity == :error
      assert hd(findings).message =~ "Domain/DB call in mount"
    end

    test "flags domain module call in mount" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          customers = Finance.list_customers(tenant: socket.assigns.tenant)
          {:ok, assign(socket, :customers, customers)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).message =~ "Domain/DB call"
    end

    test "flags Data.load_ call in mount" do
      contents = """
      defmodule BankAccountsLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          accounts = Data.load_bank_accounts(socket.assigns.tenant)
          {:ok, assign(socket, :accounts, accounts)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert length(findings) == 1
    end

    test "flags Repo.all in mount" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          items = Repo.all(Item)
          {:ok, assign(socket, :items, items)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert length(findings) == 1
    end

    test "flags multiple DB calls — one finding per line" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          customers = Finance.list_customers()
          accounts = Banking.list_accounts()
          {:ok, assign(socket, customers: customers, accounts: accounts)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert length(findings) == 2
    end

    test "passes when call is inside if connected?(socket) do ... end block" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          if connected?(socket) do
            customers = Finance.list_customers()
            socket = assign(socket, :customers, customers)
          end

          {:ok, socket}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert findings == []
    end

    test "flags call outside connected? block even when block exists" do
      contents = """
      defmodule BankAccountsLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          if connected?(socket) do
            send(self(), :subscribe)
          end

          accounts = Data.load_bank_accounts(socket.assigns.tenant)
          {:ok, assign(socket, :accounts, accounts)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).message =~ "Domain/DB call"
    end

    test "passes for non-LiveView file" do
      contents = """
      defmodule SyncWorker do
        def mount(_params, _session, socket) do
          Finance.list_customers()
          {:ok, socket}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@non_live_path, contents)
      assert findings == []
    end

    test "passes when DB call is in handle_event, not mount" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          {:ok, assign(socket, :items, [])}
        end

        def handle_event("load", _params, socket) do
          items = Finance.list_items()
          {:noreply, assign(socket, :items, items)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert findings == []
    end

    test "passes when mount only assigns static values" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          {:ok, assign(socket, count: 0, loading: true)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert findings == []
    end

    test "skips comment lines and doc heredocs" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        @doc \"\"\"
        Mounts the dashboard. Finance.list_customers() is used here.
        \"\"\"
        def mount(_params, _session, socket) do
          # Finance.list_customers()
          {:ok, socket}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert findings == []
    end

    test "does NOT flag Ash.Query. or Ash.Changeset. (builders, not execution)" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          query = Ash.Query.filter(Account, active: true)
          changeset = Ash.Changeset.for_create(Account, :create, %{})
          {:ok, assign(socket, query: query, changeset: changeset)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert findings == []
    end

    test "does NOT flag Templates. (static in-memory data)" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          templates = Templates.list_all()
          {:ok, assign(socket, :templates, templates)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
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

          customers = Finance.list_customers()
          {:ok, assign(socket, :customers, customers)}
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF014"
    end

    test "flags local helper call when helper body contains domain/DB patterns" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          socket = load_data(socket)
          {:ok, socket}
        end

        defp load_data(socket) do
          customers = Finance.list_customers()
          assign(socket, :customers, customers)
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF014"
    end

    test "flags non-load-prefixed helper when helper body hits DB" do
      contents = """
      defmodule ImportJobHistoryLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          socket = reset_and_load_jobs(socket)
          {:ok, socket}
        end

        defp reset_and_load_jobs(socket) do
          jobs = Ash.read!(ImportJob)
          assign(socket, :jobs, jobs)
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)

      assert length(findings) == 1
      assert hd(findings).rule == "BF014"
    end

    test "passes local helper call when helper body has no domain/DB patterns" do
      contents = """
      defmodule DashboardLive do
        use BackfillWeb, :live_view

        def mount(_params, _session, socket) do
          socket = setup_assigns(socket)
          {:ok, socket}
        end

        defp setup_assigns(socket) do
          assign(socket, count: 0, loading: true)
        end
      end
      """

      findings = DisconnectedMountQuery.check(@live_path, contents)
      assert findings == []
    end
  end
end
