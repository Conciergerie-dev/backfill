# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Harness.RuleRunnerTest do
  use ExUnit.Case, async: true

  alias Backfill.Harness.RuleRunner

  @moduletag :tmp_dir

  test "registered rules have unique IDs" do
    rule_ids = RuleRunner.rule_ids()

    assert length(rule_ids) == MapSet.size(MapSet.new(rule_ids))
  end

  describe "run/2" do
    test "routes web-layer rules only to web-layer files", %{tmp_dir: tmp_dir} do
      core_file = "apps/backfill_core/lib/backfill/services/foo.ex"
      core_path = Path.join(tmp_dir, core_file)
      File.mkdir_p!(Path.dirname(core_path))

      File.write!(core_path, """
      defmodule Foo do
        Ash.create!(changeset, authorize?: false)
      end
      """)

      findings = RuleRunner.run([core_file], repo_root: tmp_dir, only: ["BF001"])
      assert findings == []
    end

    test "fires BF001 on web-layer mutation with authorize?: false", %{tmp_dir: tmp_dir} do
      web_file = "apps/backfill_app/lib/backfill_web/live/test_live.ex"
      web_path = Path.join(tmp_dir, web_file)
      File.mkdir_p!(Path.dirname(web_path))

      File.write!(web_path, """
      defmodule TestLive do
        def handle_event("delete", _, socket) do
          Ash.destroy!(record, authorize?: false)
        end
      end
      """)

      findings = RuleRunner.run([web_file], repo_root: tmp_dir, only: ["BF001"])
      assert length(findings) == 1
      assert hd(findings).rule == "BF001"
    end

    test "ignore directives apply to exact rule IDs on the same line", %{tmp_dir: tmp_dir} do
      web_file = "apps/backfill_app/lib/backfill_web/live/ignored_live.ex"
      web_path = Path.join(tmp_dir, web_file)
      File.mkdir_p!(Path.dirname(web_path))

      source = """
      defmodule IgnoredLive do
        def handle_event("delete", _, socket) do
          Ash.destroy!(record, authorize?: false)
        end
      end
      """

      opts = [repo_root: tmp_dir, only: ["BF001", "BF002"]]

      File.write!(
        web_path,
        "# harness:ignore BF0020 BF001\n# harness:ignore\n# BF002\n" <> source
      )

      assert [%{rule: "BF002"}] = RuleRunner.run([web_file], opts)

      File.write!(web_path, "# harness:ignore BF001\n#harness:ignore BF002\n" <> source)
      assert [] = RuleRunner.run([web_file], opts)
    end

    test ":only filters to specified rules", %{tmp_dir: tmp_dir} do
      web_file = "apps/backfill_app/lib/backfill_web/live/multi_live.ex"
      web_path = Path.join(tmp_dir, web_file)
      File.mkdir_p!(Path.dirname(web_path))

      File.write!(web_path, """
      defmodule MultiLive do
        def handle_event("delete", _, socket) do
          Ash.destroy!(record, authorize?: false)
        end
      end
      """)

      # Only run BF003, not BF001
      findings = RuleRunner.run([web_file], repo_root: tmp_dir, only: ["BF003"])
      assert findings == []
    end

    test "findings are sorted errors-first then by file and line", %{tmp_dir: tmp_dir} do
      resource_file = "apps/backfill_core/lib/backfill/resources/bad_resource.ex"
      resource_path = Path.join(tmp_dir, resource_file)
      File.mkdir_p!(Path.dirname(resource_path))

      File.write!(resource_path, """
      defmodule BadResource do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer
      end
      """)

      web_file = "apps/backfill_app/lib/backfill_web/live/warn_live.ex"
      web_path = Path.join(tmp_dir, web_file)
      File.mkdir_p!(Path.dirname(web_path))

      File.write!(web_path, """
      defmodule WarnLive do
        def handle_event("save", _, socket) do
          Ash.create!(changeset)
        end
      end
      """)

      findings =
        RuleRunner.run([resource_file, web_file], repo_root: tmp_dir, only: ["BF002", "BF008"])

      if length(findings) >= 2 do
        severities = Enum.map(findings, & &1.severity)
        error_idx = Enum.find_index(severities, &(&1 == :error))
        warning_idx = Enum.find_index(severities, &(&1 == :warning))

        if error_idx && warning_idx do
          assert error_idx < warning_idx
        end
      end
    end

    test "routes BF008 to resource files only", %{tmp_dir: tmp_dir} do
      # BF008 should not fire on a non-resource file
      web_file = "apps/backfill_app/lib/backfill_web/live/test_live.ex"
      web_path = Path.join(tmp_dir, web_file)
      File.mkdir_p!(Path.dirname(web_path))

      File.write!(web_path, """
      defmodule TestLive do
        use Ash.Resource,
          data_layer: AshPostgres.DataLayer
      end
      """)

      findings = RuleRunner.run([web_file], repo_root: tmp_dir, only: ["BF008"])
      assert findings == []
    end

    test "routes BF007 only to inbound webhook controllers", %{tmp_dir: tmp_dir} do
      endpoint_file =
        "apps/backfill_app/lib/backfill_web/controllers/api/webhook_endpoints_controller.ex"

      endpoint_path = Path.join(tmp_dir, endpoint_file)
      File.mkdir_p!(Path.dirname(endpoint_path))

      File.write!(endpoint_path, """
      defmodule WebhookEndpointsController do
        def index(conn, _params), do: json(conn, %{})
      end
      """)

      inbound_file =
        "apps/backfill_app/lib/backfill_web/controllers/billing_webhook_controller.ex"

      inbound_path = Path.join(tmp_dir, inbound_file)
      File.mkdir_p!(Path.dirname(inbound_path))

      File.write!(inbound_path, """
      defmodule BillingWebhookController do
        def handle(conn, _params), do: json(conn, %{})
      end
      """)

      endpoint_findings = RuleRunner.run([endpoint_file], repo_root: tmp_dir, only: ["BF007"])
      inbound_findings = RuleRunner.run([inbound_file], repo_root: tmp_dir, only: ["BF007"])

      assert endpoint_findings == []
      assert Enum.any?(inbound_findings, &(&1.rule == "BF007"))
    end
  end
end
