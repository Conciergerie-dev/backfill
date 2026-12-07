# Copyright 2026 Backfill, Inc. SPDX-License-Identifier: AGPL-3.0-only

defmodule Backfill.Finance.FxRevaluationHostInventoryTest do
  use ExUnit.Case, async: true

  @core_root Path.expand("../../..", __DIR__)
  @lib_root Path.join(@core_root, "lib")

  test "the authenticated Mix task is the only live post host" do
    post_hosts = source_hits(~r/FxRevaluation\.post\(/)

    assert post_hosts == [
             Path.join(@lib_root, "mix/tasks/backfill.fx.revaluation.ex")
           ]
  end

  test "retired fanout shims and automatic scheduling remain absent" do
    refute File.exists?(Path.join(@lib_root, "backfill/workers/fx_revaluation_fanout_worker.ex"))

    refute File.exists?(Path.join(@lib_root, "backfill/workers/fx_revaluation_tenant_worker.ex"))

    project_root = Path.expand("../..", @core_root)

    cron_sources =
      [Path.join(project_root, "config/**/*.exs"), Path.join(project_root, "config/**/*.ex")]
      |> Enum.flat_map(&Path.wildcard/1)
      |> Enum.map_join("\n", &File.read!/1)

    refute cron_sources =~ "FxRevaluationFanoutWorker"
    refute cron_sources =~ "FxRevaluationTenantWorker"
  end

  test "FX posting and reversal use only their registered host-specific writers" do
    assert source_hits(~r/FxRevaluationReversalWorker\.enqueue\(/) == [
             Path.join(@lib_root, "backfill/finance/fx_revaluation.ex")
           ]

    direct_journal_writers =
      @lib_root
      |> Path.join("**/*fx_revaluation*.ex")
      |> Path.wildcard()
      |> Enum.filter(&(File.read!(&1) =~ ~r/Ledger\.create_journal_entry/))
      |> Enum.sort()

    assert direct_journal_writers == [
             Path.join(@lib_root, "backfill/workers/fx_revaluation_reversal_worker.ex")
           ]
  end

  defp source_hits(pattern) do
    @lib_root
    |> Path.join("**/*.ex")
    |> Path.wildcard()
    |> Enum.filter(&(File.read!(&1) =~ pattern))
    |> Enum.sort()
  end
end
