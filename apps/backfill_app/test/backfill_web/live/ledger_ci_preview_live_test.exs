# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule BackfillWeb.LedgerCIPreviewLiveTest do
  use BackfillWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias Backfill.AccountsFixtures
  alias Backfill.LedgerCI.SpeculativePreview.Result
  alias Backfill.LedgerCI.TransitionPlanner.Plan

  defmodule PreviewFacade do
    def preview(attrs, opts) do
      send(
        Application.fetch_env!(:backfill_app, :ledger_ci_preview_test_pid),
        {:preview, attrs, opts}
      )

      {:ok,
       %Result{
         base_version_id: attrs.base_version_id,
         hypothetical_version_id: "30000000-0000-0000-0000-000000000001",
         planner_latency_ms: 12.34,
         plan: %Plan{
           status: :planned,
           semantic_hash: String.duplicate("a", 64),
           entries_created: [
             %{
               role: :replacement,
               status: :posted,
               posting_period: "2026-07",
               lines: [%{account_id: "50000000-0000-0000-0000-000000000001"}]
             }
           ],
           invariant_results: [%{name: :entry_balance, status: :passed, blocking: true}]
         }
       }}
    end
  end

  setup do
    previous = Application.get_env(:backfill_app, :ledger_ci_speculative_preview_facade)

    Application.put_env(
      :backfill_app,
      :ledger_ci_speculative_preview_facade,
      PreviewFacade
    )

    Application.put_env(:backfill_app, :ledger_ci_preview_test_pid, self())

    on_exit(fn ->
      if previous do
        Application.put_env(:backfill_app, :ledger_ci_speculative_preview_facade, previous)
      else
        Application.delete_env(:backfill_app, :ledger_ci_speculative_preview_facade)
      end

      Application.delete_env(:backfill_app, :ledger_ci_preview_test_pid)
    end)

    :ok
  end

  test "the authenticated route redirects unauthenticated users to login" do
    assert {:error, {:redirect, %{to: "/log-in?return_to=%2Fledger-ci%2Fpreview"}}} =
             live(build_conn(), ~p"/ledger-ci/preview")
  end

  test "tenant members cannot open the preview surface", %{conn: conn} do
    {user, tenant, tenant_user, _actor} = AccountsFixtures.member_fixture()
    conn = log_in_user(conn, user, tenant, tenant_user)

    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/ledger-ci/preview")
  end

  test "admin mount is disconnected-safe and does not invoke the facade", %{conn: conn} do
    {user, tenant, tenant_user, _actor} = AccountsFixtures.admin_fixture()
    conn = log_in_user(conn, user, tenant, tenant_user)
    Backfill.Repo.put_tenant(tenant.id)

    assert {:ok, _view, html} = live(conn, ~p"/ledger-ci/preview")
    assert html =~ "LedgerCI Transition Preview"
    assert html =~ "Hypothetical transaction patch"
    refute_received {:preview, _attrs, _opts}
  end

  test "admin preview is actor-bound, visibly uncertified, timed, and has no approval path", %{
    conn: conn
  } do
    {user, tenant, tenant_user, actor} = AccountsFixtures.admin_fixture()
    conn = log_in_user(conn, user, tenant, tenant_user)
    Backfill.Repo.put_tenant(tenant.id)

    {:ok, view, _html} = live(conn, ~p"/ledger-ci/preview")

    before_counts = persistence_counts()
    version_id = "30000000-0000-0000-0000-000000000000"

    html =
      view
      |> form("#ledger-ci-preview-form",
        preview: %{
          base_version_id: version_id,
          transaction_patch: Jason.encode!(%{"total_amount" => "125.00"}),
          candidate_config:
            Jason.encode!(%{
              "policy" => %{
                "id" => "a1b2c3d4-e5f6-4a5b-8c9d-0e1f2a3b4c5d",
                "posting_mode" => "auto_post"
              }
            })
        }
      )
      |> render_submit()

    assert_received {:preview, attrs, opts}
    assert attrs.base_version_id == version_id
    assert attrs.transaction_patch == %{"total_amount" => "125.00"}
    assert opts[:tenant] == tenant.id
    assert opts[:actor].user.id == actor.user.id

    assert html =~ "Speculative — not certified"
    assert html =~ "12.34 ms"
    assert html =~ String.duplicate("a", 64)
    assert has_element?(view, ~s(#speculative-preview-result[data-approvable="false"]))
    refute has_element?(view, ~s([phx-click*="approve"]))
    refute has_element?(view, ~s([phx-submit*="approve"]))
    assert persistence_counts() == before_counts
  end

  defp persistence_counts do
    for table <- [
          "canonical_versions",
          "policy_runs",
          "finance_journal_entries",
          "ledger_mutation_groups",
          "canonical_mutations"
        ],
        into: %{} do
      count = Backfill.Repo.query!("SELECT count(*) FROM #{table}", []).rows |> hd() |> hd()
      {table, count}
    end
  end
end
